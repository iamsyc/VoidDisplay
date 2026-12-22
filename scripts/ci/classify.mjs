import { execFileSync } from "node:child_process";
import { appendFileSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { parseArgs } from "node:util";
import { selectUITests } from "../lib/ui_test_selection.mjs";

const { values: args } = parseArgs({ options: {
    base: { type: "string" },
    head: { type: "string" },
    "paths-only": { type: "boolean" },
    "github-output": { type: "string", default: process.env.GITHUB_OUTPUT },
    summary: { type: "string" },
} });
const { base, head } = args;
if (!base || !head) throw new Error("--base and --head are required.");

function git(...command) {
    return execFileSync("git", command, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
}

function commit(ref) {
    try {
        return git("rev-parse", "--verify", "--quiet", "--end-of-options", ref + "^{commit}").trim();
    } catch (error) {
        if (error.status === 1) return null;
        throw error;
    }
}

// A rename or copy touches both paths. Keep the NUL delimiters until each
// field has been decoded, including paths containing tabs and newlines.
function entries(diff) {
    const fields = diff.split("\0");
    const changes = [];
    for (let i = 0; i < fields.length - 1;) {
        const status = fields[i++];
        const old_path = fields[i++];
        const paired = /^[RC]/.test(status);
        const new_path = paired ? fields[i++] : null;
        if (!status || !old_path || (paired && !new_path)) throw new Error("Incomplete git name-status record");
        changes.push({ status, old_path, new_path });
    }
    return changes;
}

function changesBetween(from, to) {
    const changes = entries(git("diff", "--name-status", "-z", "-M", "-C", "--find-copies-harder", from, to, "--"));
    const paths = new Set();
    function add(records) {
        for (const { old_path, new_path } of records) {
            paths.add(old_path);
            if (new_path) paths.add(new_path);
        }
    }
    add(changes);
    if (args["paths-only"]) {
        // The candidate audit includes reverted changes, intermediate names and local work.
        add(entries(git("log", "--format=", "--name-status", "--diff-merges=first-parent", "-z", "-M", from + ".." + to, "--")));
        add(entries(git("diff", "--cached", "--name-status", "-z", "-M", to, "--")));
        add(entries(git("diff", "--name-status", "-z", "-M", "--")));
        for (const file of git("ls-files", "--others", "--exclude-standard", "-z").split("\0")) {
            if (file) paths.add(file);
        }
    }
    return { changed_entries: changes, changed_files: [...paths].sort() };
}

const { categories } = JSON.parse(readFileSync(new URL("./classification-rules.json", import.meta.url), "utf8"));
function matcher({ exact, prefixes, globs }) {
    const names = new Set(exact);
    // The policy uses '*' to match any string, including directory separators.
    const patterns = globs.map(glob => new RegExp("^" + glob.split("*")
        .map(part => part.replace(/[.*+?^$()|[\]\\]/g, "\\$&")).join(".*") + "$", "s"));
    return file => names.has(file) || prefixes.some(prefix => file.startsWith(prefix)) ||
        patterns.some(pattern => pattern.test(file));
}

function classify(files, full) {
    const rules = Object.fromEntries(Object.entries(categories).map(([name, rule]) => [name, matcher(rule)]));
    const names = Object.keys(rules).filter(name => name !== "static_only" && name !== "docs");
    const flags = Object.fromEntries(names.map(name => [name + "_relevant", full || files.some(rules[name])]));
    // A documentation glob can overlap a product or dependency path (e.g. docs/Package.resolved).
    flags.docs_only = !flags.code_relevant && files.length > 0 && files.every(rules.docs);
    flags.unknown_relevant = files.some(file => !rules.docs(file) && !names.some(name => rules[name](file)));
    const runtimeScript = full || files.some(file => rules.script(file) && !rules.static_only(file));
    const pr = process.env.EVENT_NAME === "pull_request";
    const push = process.env.EVENT_NAME === "push" && !flags.docs_only;
    const uiOnly = pr && flags.ui_relevant && files.length > 0 &&
        files.every(file => /^(UITests\/|docs\/|README.*\.md$)/s.test(file));
    const shared = push || flags.dependency_manifest_relevant || flags.unknown_relevant || runtimeScript;
    const requirements = {
        requires_static: !flags.docs_only,
        requires_dependency_review: pr && flags.dependency_manifest_relevant,
        requires_unit: !uiOnly && (shared || flags.product_code_relevant || flags.test_code_relevant),
        requires_xcode_build: !uiOnly && (shared || flags.product_code_relevant || flags.acceptance_tool_relevant || flags.ui_relevant),
        requires_ui_smoke: shared || flags.ui_relevant,
        requires_release_smoke: push || (pr && process.env.BASE_REF === "main" &&
            (flags.release_relevant || flags.dependency_manifest_relevant || flags.unknown_relevant)),
    };
    const change_scope = !flags.code_relevant ? "non_code" : flags.ui_relevant ? "ui_code" : "code";
    const ui_selectors = requirements.requires_ui_smoke ? selectUITests(files, file => readFileSync(file, "utf8")) : [];
    return { change_scope, ...flags, ...requirements, ui_selectors };
}

function publish(changes, full) {
    const { ui_selectors, ...fields } = classify(changes.changed_files, full);
    const summary = { base, head, reason: full ? "full_scan" : "diff", ...changes, ...fields, ui_selectors };
    const destination = args.summary || path.join(process.env.AI_TMP_DIR, "classify", Date.now() + "-" + process.pid, "classify-summary.json");
    mkdirSync(path.dirname(destination), { recursive: true });
    const tmp = destination + "." + process.pid + ".tmp";
    try {
        writeFileSync(tmp, JSON.stringify(summary, null, 2) + "\n", { flag: "wx" });
        renameSync(tmp, destination);
    } finally {
        rmSync(tmp, { force: true });
    }
    const output = args["github-output"];
    if (output) {
        mkdirSync(path.dirname(output), { recursive: true });
        const lines = Object.entries({ ...fields, ui_selectors_json: JSON.stringify(ui_selectors) });
        appendFileSync(output, lines.map(([key, value]) => key + "=" + value + "\n").join(""));
    }
    console.log("[INFO] Change scope:", fields.change_scope, "Classification summary:", destination);
}

const from = /^0+$/.test(base) ? null : commit(base);
const to = commit(head);
const changes = from && to ? changesBetween(from, to) : null;
if (args["paths-only"]) console.log(JSON.stringify(changes?.changed_files ?? null));
else publish(changes ?? { changed_entries: [], changed_files: [] }, !changes);
