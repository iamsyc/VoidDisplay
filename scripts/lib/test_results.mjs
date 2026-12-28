import {existsSync, readFileSync, readdirSync, realpathSync, writeFileSync} from "node:fs";
import {fileURLToPath} from "node:url";
import {createHash} from "node:crypto";
import {core, desktopSafety, integration, stability, reconcile} from "./verification.mjs";

export function tapResults(tap) {
    const rows = [...tap.matchAll(/^(not ok|ok) (\d+) - (.+)$/gm)];
    const plans = [...tap.matchAll(/^1\.\.(\d+)\s*$/gm)];
    const totals = [...tap.matchAll(/^# tests (\d+)$/gm)];
    if (!rows.length || plans.length !== 1 || +plans[0][1] !== rows.length ||
        totals.length !== 1 || +totals[0][1] !== rows.length ||
        rows.some((m,i) => +m[2] !== i + 1) || /^Bail out!/m.test(tap)) throw new Error("Incomplete TAP output");
    return rows.map(([,state,,title]) => ({
        id: "tap/" + title.split(/\s+# (?:SKIP|TODO)/i)[0],
        status: / # (SKIP|TODO)/i.test(title) ? "skipped" : state === "ok" ? "passed" : "failed"
    }));
}

export function goResults(log) {
    const pending = new Set();
    const results = [];
    for (const line of log.trim().split("\n")) {
        const {Package: pkg, Test: test, Action: action} = JSON.parse(line);
        if (!pkg) throw new Error("Missing Go package");
        const id = "go/" + pkg + (test ? "/" + test : "");
        if (["start","run"].includes(action)) {
            if (pending.has(id) || (test && !pending.has("go/" + pkg))) throw new Error("Invalid Go start: " + id);
            pending.add(id);
        }
        if (!["pass","fail","skip"].includes(action)) continue;
        if (!pending.delete(id)) throw new Error("Unmatched Go result: " + id);
        results.push({id, package: !test, status: {pass:"passed",fail:"failed",skip:"skipped"}[action]});
    }
    if (pending.size || !results.some(r => r.package) || !results.some(r => !r.package)) {
        throw new Error("Incomplete Go records: " + [...pending].join(", "));
    }
    return results;
}

export function checkRace(log, iterations) {
    const cases = goResults(log);
    const totals = new Map();
    for (const {id, status} of cases) {
        if (status !== "passed") throw new Error("Non-passing Go race result: " + id);
        totals.set(id,(totals.get(id) ?? 0)+1);
    }
    const packages = new Set(cases.filter(c=>c.package).map(c=>c.id));
    const expected = new Set(integration.filter(id=>id.startsWith("go/")));
    for (const id of expected) {
        if (!totals.has(id)) throw new Error("Missing Go race case: " + id);
    }
    for (const [id,count] of totals) {
        if (!expected.has(id)) throw new Error("Unexpected Go race case: " + id);
        if (count !== (packages.has(id) ? 1 : iterations)) throw new Error("Inconsistent Go repetitions: " + id);
    }
    return packages.size;
}

// Swift Testing also searches source locations. A bare suite list must not
// select every other suite in a file named after the first one.
export function swiftFilter(filter) {
    const names = filter.match(/^\((?:\?:)?([^()]+)\)$/)?.[1] ?? filter;
    if (!/^\w+(?:Tests|Suite)(?:\|\w+(?:Tests|Suite))*$/.test(names)) return filter;
    return `(?:^(?:${names})\\.|\\.(?:${names})/)`;
}

function swiftPattern(filter) {
    return new RegExp(swiftFilter(filter));
}

export function unitCaseKey(input, {swift, xcode, go, os, arch}) {
    return createHash("sha256").update(["unit", input, JSON.stringify([swift,xcode]),
        process.version, go ?? "", os, arch, ""].join("\0")).digest("hex");
}

// A crashed runner may leave no terminal method IDs. Apply the original
// selectors to the methods of the proposed replacement, including cached runs.
function overlap({failed, swift_scope, incomplete}, ids) {
    const matched = new Set(failed.filter(id => ids.has(id)));
    for (const language of incomplete ?? []) {
        if ([...ids].some(id => id.startsWith(language + "/"))) matched.add(language + "/*");
    }
    if (swift_scope) {
        const patterns = swift_scope.filters.map(swiftPattern);
        for (const id of ids) {
            if (/^(go|tap)\//.test(id)) continue;
            if (!patterns.length || patterns.some(pattern => pattern.test(id))) matched.add(id);
        }
    }
    return [...matched].slice(0,10).join(", ");
}

// The same lookup governs fresh runs, resumed checkpoints and final acceptance.
export function unitConflict(ledger, {case_key, scope_key}, cases) {
    if (scope_key && existsSync(ledger + "/failures/" + scope_key)) return "scope " + scope_key;
    const dir = ledger + "/unit/failures/" + case_key;
    if (!existsSync(dir)) return null;
    const ids = new Set(cases.map(c => c.id));
    for (const name of readdirSync(dir).filter(name => name.endsWith(".json"))) {
        const path = dir + "/" + name;
        let match;
        try { match = overlap(JSON.parse(readFileSync(path)), ids); }
        catch { return "unreadable failure record (" + path + ")"; }
        if (match) return match + " (" + path + ")";
    }
    return null;
}

export function safetyCases(cases) {
    if (!Array.isArray(cases)) return null;
    const selected = cases.filter(c => desktopSafety.includes(c?.id));
    return reconcile(desktopSafety, selected).length ? null : selected;
}

function integrationResults(js, go) {
    const cases = [], errors = [];
    for (const [source, parser, id] of [[js,tapResults,"tap"],[go,goResults,"go"]]) {
        if (!source) continue;
        try { cases.push(...parser(readFileSync(source,"utf8"))); }
        catch { errors.push({id, reason:"malformed_or_incomplete"}); }
    }
    return {cases, errors};
}

// Swift may exit before collection. Inspect the two independent streams even
// then, without turning a Swift-only failure into an integration failure.
function integrationFailures(js, go, jsStatus, goStatus) {
    const {cases, errors} = integrationResults(js, go);
    const incomplete = errors.map(e => e.id);
    const failed = reconcile(integration, cases).map(e => e.id)
        .filter(id => !incomplete.includes(id.split("/")[0]));
    for (const [language, status] of [["tap", jsStatus], ["go", goStatus]]) {
        if (status !== "0" && !incomplete.includes(language) && !failed.some(id => id.startsWith(language + "/"))) {
            incomplete.push(language);
        }
    }
    return {failed, incomplete};
}

export function checkSwift(mode, cases, discovered, filters) {
    const selected = new Set();
    const errors = [];
    for (const filter of filters) {
        const pattern = swiftPattern(filter);
        const matching = discovered.filter(id => pattern.test(id));
        if (!matching.length) errors.push({id:filter, reason:"selector_not_found"});
        for (const id of matching) selected.add(id);
    }
    if (!filters.length) for (const id of discovered) selected.add(id);
    if (mode === "stability") for (const id of stability) selected.add(id);
    if (mode === "full") for (const id of core) selected.add(id);
    const optional = cases.filter(item => item.status === "skipped" && !filters.length &&
        item.id.startsWith("DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/") &&
        process.env.VOIDDISPLAY_ENCODER_HARDWARE_TESTS !== "1").map(item => item.id);
    const required = [...selected].filter(id => !optional.includes(id));
    for (const {id} of cases) if (!selected.has(id)) errors.push({id,reason:"unexpected_method"});
    return {required, optional, errors};
}

function collect([mode, dir, out, js, go, ...filters]) {
    const cases = JSON.parse(readFileSync(dir + "/swift.json"));
    const discovered = readFileSync(dir + "/discovered.txt","utf8").trim().split("\n").filter(Boolean);
    if (!cases.length || !discovered.length) throw new Error("No Swift results or discovery");
    const {required, optional, errors} = checkSwift(mode, cases, discovered, filters);
    const other = integrationResults(js,go);
    cases.push(...other.cases);
    errors.push(...other.errors);
    if (mode === "full") required.push(...integration);
    errors.push(...reconcile(required, cases.filter(c => !optional.includes(c.id))));
    const packages = cases.filter(c => c.package).length;
    const metadata = JSON.parse(readFileSync(dir + "/input.json"));
    if (metadata.coverage === "YES") {
        const modules = new Set(discovered.map(id => id.split(".", 1)[0]));
        for (const name of modules) if (!/^\w+$/.test(name)) throw new Error(`Invalid Swift test module: ${name}`);
        writeFileSync(dir + "/coverage-modules.txt", [...modules].sort().join("\n") + "\n");
    }
    const hasSafety = !errors.length && safetyCases(cases) !== null;
    writeFileSync(out, JSON.stringify({...metadata,mode,filters,required,optional,errors,packages,cases,hasSafety}));
    if (errors.length) {
        console.error("Test evidence failed:", errors.slice(0,20));
        process.exitCode = 1;
    }
}

if (existsSync(process.argv[1] ?? "") && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
    if (["--stability-filter","--desktop-filter"].includes(process.argv[2])) {
        const ids = process.argv[2] === "--desktop-filter" ? desktopSafety : stability;
        console.log(ids.map(id => id.split("(")[0].replaceAll(".", "\\.")).join("|"));
    } else if (process.argv[2] === "--prepare") {
        // Each run owns a fresh directory. Finish all inputs before any runner starts.
        const [, , , dir, fingerprint, run, swift, xcode, coverage, go, os, arch, ...filters] = process.argv;
        const input = {fingerprint, run, swift, xcode, coverage};
        writeFileSync(dir + "/input.json", JSON.stringify(input, null, 2) + "\n");
        if (filters.length) writeFileSync(dir + "/filters", filters.map(swiftFilter).join("\0") + "\0");
        console.log(unitCaseKey(fingerprint, {swift, xcode, go, os, arch}));
    } else if (process.argv[2] === "--integration-inventory") {
        // Offline review only. Never refresh the expected set during collection.
        const [, , , js, go] = process.argv;
        const cases = [...tapResults(readFileSync(js,"utf8")), ...goResults(readFileSync(go,"utf8"))];
        const ids = cases.map(c => c.id).sort();
        if (cases.some(c=>c.status !== "passed") || new Set(ids).size !== ids.length) {
            throw new Error("Inventory requires one passing result per identity");
        }
        console.log(JSON.stringify(ids, null, 2));
    } else if (process.argv[2] === "--integration-failures") {
        console.log(JSON.stringify(integrationFailures(...process.argv.slice(3))));
    } else if (process.argv[2] === "--race") {
        console.log(checkRace(readFileSync(process.argv[3],"utf8"),Number(process.argv[4])));
    } else if (process.argv[2] === "--overlap") {
        const [, , , ledger, case_key, path, scope_key] = process.argv;
        console.log(unitConflict(ledger, {case_key, scope_key}, JSON.parse(readFileSync(path)).cases) ?? "");
    } else collect(process.argv.slice(2));
}
