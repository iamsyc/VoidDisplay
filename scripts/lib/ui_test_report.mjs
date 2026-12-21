import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, readdirSync, realpathSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const quote = value => `'${value.replaceAll("'", "'\"'\"'")}'`;
const walk = node => [node, ...(node.children ?? []).flatMap(walk)];
const sumKnown = values => values.length && values.every(value => Number.isFinite(value)) ? values.reduce((a, b) => a + b, 0) : null;

// A method, its suite and the enclosing target all cover the same failure.
export function uiConflict(directory, wanted) {
    if (!existsSync(directory)) return null;
    for (const name of readdirSync(directory).filter(name => name.endsWith(".json"))) {
        const path = directory + "/" + name;
        try {
            const {selectors} = JSON.parse(readFileSync(path));
            const match = selectors.find(s => wanted.some(w => s === w || s.startsWith(w + "/") || w.startsWith(s + "/")));
            if (match) return match + " (" + path + ")";
        } catch { return "unreadable failure record (" + path + ")"; }
    }
    return null;
}

export function uiMethods(root, selectors = ["VoidDisplayUITests"]) {
    const directory = root + "/UITests/VoidDisplayUITests";
    const methods = [];
    for (const file of readdirSync(directory,{recursive:true}).filter(f => f.endsWith(".swift"))) {
        const source = readFileSync(directory+"/"+file,"utf8").replace(/\/\*[\s\S]*?\*\//g,"");
        const suites = [...source.matchAll(/^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase\b/gm)];
        if (suites.length > 1) throw new Error("Use one UI test class per file: " + file);
        const suite = suites[0]?.[1];
        if (!suite) continue;
        for (const [,name] of source.matchAll(/^\s*func (test\w+)\s*\(\s*\)/gm)) {
            methods.push(`VoidDisplayUITests/${suite}/${name}`);
        }
    }
    const matches = (id,selector) => id === selector || id.startsWith(selector+"/");
    if (!methods.length || selectors.some(s => !methods.some(id => matches(id,s)))) throw new Error("Missing UI selector");
    return methods.filter(id => selectors.some(s => matches(id,s))).sort();
}

export function validUIResults(cases, expected) {
    return expected.length > 0 && cases.length === expected.length && cases.every(item => item.result === "Passed") &&
        JSON.stringify(cases.map(c => c.selector).sort()) === JSON.stringify([...expected].sort());
}

export function uiTestReport(tests, log, destination, reused = false) {
    const runs = new Map();
    let current, firstFailure;
    let launches = 0;
    for (const line of log.split("\n")) {
        const failure = line.match(/Test Case '-\[(\w+)\.(\w+) (\w+)\]' failed/);
        if (failure) firstFailure ??= failure.slice(1).join("/");
        const start = line.match(/Test Case '-\[(\w+)\.(\w+) (\w+)\]' started/);
        if (start) {
            const selector = start.slice(1).join("/");
            current = runs.get(selector) ?? { entries: 0, launches: 0, steps: [], activeSteps: [], failure_step: null };
            current.entries++;
            runs.set(selector, current);
        }
        if (/\bLaunch com\.developerchen\.voiddisplay\.ui-app\s*$/.test(line)) {
            launches++;
            if (current) current.launches++;
        }
        const step = line.match(/\[UI_STEP\] (.+)/)?.[1];
        if (current && step) { current.steps.push(step); current.activeSteps.push(step); }
        if (current && line.includes("[UI_STEP_END]")) current.activeSteps.pop();
        if (current && /error:|failed -|Assertion Failure/.test(line)) current.failure_step ??= current.activeSteps.at(-1) ?? null;
        if (/Test Case '.+' (passed|failed|skipped) \(/.test(line)) current = undefined;
    }
    const cases = (tests.testNodes ?? []).flatMap(walk).filter(node => node.nodeType === "Test Case").map(node => {
        const url = node.nodeIdentifierURL ?? "";
        const selector = decodeURIComponent(url.slice(url.indexOf("/VoidDisplayUITests") + 1));
        const run = runs.get(selector);
        return {
            selector,
            result: node.result,
            entered: Boolean(run?.entries),
            entries: run?.entries ?? 0,
            duration_seconds: node.durationInSeconds ?? null,
            launches: run?.launches ?? null,
            steps: run?.steps ?? [],
            failure_step: run?.failure_step ?? null,
            rerun_command: node.result === "Passed" ? null : `scripts/ci/ui_smoke.sh --only-testing ${quote(selector)} --destination ${quote(destination)} --rerun`
        };
    });
    firstFailure ??= cases.find(c=>c.result !== "Passed")?.selector ?? null;
    cases.sort((a, b) => (b.duration_seconds ?? 0) - (a.duration_seconds ?? 0));
    const recordedLaunches = log ? launches : null;
    return {
        schema_version: 2,
        entered: runs.size > 0,
        first_failure: firstFailure,
        evidence_reused: reused,
        total_tests: cases.length,
        recorded_launches: recordedLaunches,
        executed_launches: reused ? 0 : recordedLaunches,
        test_duration_seconds: sumKnown(cases.map(item => item.duration_seconds)),
        cases
    };
}

export function combineUITestReports(reports, reused = false) {
    const cases = reports.flatMap((report, index) => report.cases.map(item => ({ ...item, attempt: item.attempt ?? index + 1 })));
    const recordedLaunches = sumKnown(reports.map(report => report.recorded_launches));
    return {
        schema_version: 2, evidence_reused: reused,
        entered: reports.some(r => r.entered),
        first_failure: reports.find(r => r.first_failure)?.first_failure ?? null,
        history: reports.flatMap(r => r.history ?? [{entered:r.entered, result_available:r.result_data_available !== false, first_failure:r.first_failure}]),
        total_tests: cases.length, unique_tests: new Set(cases.map(item => item.selector)).size,
        attempts: reports.reduce((count, report) => count + (report.attempts ?? 1), 0),
        recorded_launches: recordedLaunches, executed_launches: reused ? 0 : recordedLaunches,
        test_duration_seconds: sumKnown(reports.map(report => report.test_duration_seconds)), cases
    };
}

export function uiTestMarkdown(report) {
    const rows = report.cases.map(item => `| ${item.attempt ?? 1} | ${item.selector} | ${item.duration_seconds?.toFixed(3) ?? "unavailable"} | ${item.launches ?? "unavailable"} | ${item.result} |`);
    const failures = report.cases.filter(item => item.rerun_command).map(item =>
        `\n${item.selector}: ${item.failure_step ?? "See the result bundle for the failed activity."}\n\n\`\`\`sh\n${item.rerun_command}\n\`\`\``);
    return `# UI test report\n\n${report.total_tests} case executions; ${report.executed_launches ?? "unavailable"} app launches in this invocation; ${report.test_duration_seconds?.toFixed(3) ?? "unavailable"} s recorded test time. Evidence reused: ${report.evidence_reused}.\n\n| Attempt | Test | Seconds | Recorded launches | Result |\n| ---: | --- | ---: | ---: | --- |\n${rows.join("\n")}\n${failures.join("\n")}\n`;
}

if (existsSync(process.argv[1] ?? "") && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
    if (process.argv[2] === "--check-failures") {
        process.exit(uiConflict(process.argv[3],JSON.parse(process.argv[4])) ? 1 : 0);
    }
    if (process.argv[2] === "--verify") {
        const [root, total, ...selectors] = process.argv.slice(3);
        try {
            const cases = uiTestReport(JSON.parse(readFileSync(0,"utf8")), "", "").cases;
            process.exit(cases.length === +total && validUIResults(cases, uiMethods(root, selectors)) ? 0 : 1);
        } catch { process.exit(1); }
    }
    let report, output;
    if (process.argv[2] === "--combine") {
        const [, , , outputPath, reused, ...inputs] = process.argv;
        output = outputPath;
        report = combineUITestReports(inputs.map(input => JSON.parse(readFileSync(input, "utf8"))), reused === "true");
    } else if (process.argv[2] === "--log-only") {
        const [logPath, destination, outputPath] = process.argv.slice(3);
        output = outputPath;
        report = uiTestReport({}, existsSync(logPath) ? readFileSync(logPath, "utf8") : "", destination);
        report.result_data_available = false;
    } else {
        const [bundle, logPath, destination, outputPath, reused] = process.argv.slice(2);
        output = outputPath;
        const tests = JSON.parse(existsSync(outputPath + ".tree") ? readFileSync(outputPath + ".tree","utf8") : execFileSync("xcrun", ["xcresulttool", "get", "test-results", "tests", "--path", bundle], { encoding: "utf8", maxBuffer: 32 * 1024 * 1024 }));
        report = uiTestReport(tests, existsSync(logPath) ? readFileSync(logPath, "utf8") : "", destination, reused === "true");
    }
    writeFileSync(`${output}.json`, JSON.stringify(report, null, 2) + "\n");
    writeFileSync(`${output}.md`, uiTestMarkdown(report));
}
