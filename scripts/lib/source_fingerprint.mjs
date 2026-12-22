import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { lstatSync, readFileSync, readlinkSync } from "node:fs";
import path from "node:path";

const [root, ...scopes] = process.argv.slice(2);
if (!scopes.length) scopes.push("all");
if (!root || scopes.some(scope => !["all", "xcode", "unit", "release", "checks"].includes(scope))) {
    throw new Error("Expected repository root and fingerprint scope.");
}

function includes(scope, relative) {
    if (scope === "all") return true;
    if (/^(docs\/|README[^/]*$|AGENTS\.md$|LICENSE[^/]*$)/.test(relative)) return false;
    if (scope === "checks") return true;
    if (/^(scripts\/ci\/(test_|static[_.])|scripts\/lib\/(candidate_report|release_evidence)\.|\.github\/workflows\/)/.test(relative)) return false;
    if (scope === "xcode" && relative !== "Tests/VoidDisplayTestingSupport/TestPortAllocator.swift" &&
        /^(Tests\/|\.github\/|Tools\/(DesktopAcceptance|DisplayHostAcceptance|DisplayQualityBenchmark)\/|scripts\/dev\/(accept_candidate|verify_display_host|display_quality_benchmark)\.)/.test(relative)) return false;
    if (scope === "unit" && /^UITests\//.test(relative)) return false;
    if (scope === "release" && /^(Tests|UITests)\//.test(relative)) return false;
    return true;
}

const paths = execFileSync("git", ["ls-files", "--cached", "--others", "--exclude-standard", "-z"], {
    cwd: root,
    maxBuffer: 16 * 1024 * 1024
}).toString().split("\0").filter(Boolean);
// Within one observation, every scope sees the exact same bytes for a shared
// file. Later validation still reads the working tree again.
const hashes = scopes.map(scope => createHash("sha256").update(`voiddisplay-content-v2:${scope}\0`));
for (const relative of [...new Set(paths)].sort()) {
    const selected = hashes.filter((_, i) => includes(scopes[i], relative));
    if (!selected.length) continue;
    const absolute = path.join(root, relative);
    let stat;
    try {
        stat = lstatSync(absolute);
    } catch (error) {
        if (error.code === "ENOENT") continue;
        throw error;
    }
    if (!stat.isFile() && !stat.isSymbolicLink()) {
        throw new Error(`Unsupported repository input: ${relative}`);
    }
    const kind = stat.isSymbolicLink() ? `symlink\0${readlinkSync(absolute)}\0` : "file\0";
    const metadata = `${relative}\0${stat.mode & 0o111}\0${kind}`;
    // A fixed-size digest keeps arbitrary bytes from impersonating file metadata.
    // Reading through links also tracks content changes in their targets.
    const digest = createHash("sha256").update(readFileSync(absolute)).digest();
    for (const hash of selected) hash.update(metadata).update(digest).update("\0");
}
console.log(...hashes.map(hash => hash.digest("hex")));
