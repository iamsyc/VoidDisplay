#!/usr/bin/env node

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { matchesGlob } from "node:path";

function uploadPaths(workflowName, stepName, jobName) {
    const workflow = readFileSync(new URL(`../../.github/workflows/${workflowName}`, import.meta.url), "utf8");
    const job = jobName ? workflow.split(`  ${jobName}:\n`)[1]?.split(/^  \w+:/m)[0] : workflow;
    assert.ok(job, `Missing job: ${jobName}`);
    const step = job.split(`      - name: ${stepName}\n`)[1]?.split(/^      - name:|^  \w+:/m)[0];
    assert.ok(step, `Missing upload step: ${stepName}`);
    const value = step.match(/^          path: (.+)$/m)?.[1];
    assert.ok(value, `Missing artifact paths: ${stepName}`);
    return value === "|"
        ? step.match(/            .+\n/g).map(line => line.trim())
        : [value];
}

function selected(paths, candidate) {
    const match = pattern => matchesGlob(candidate, pattern) || candidate.startsWith(`${pattern}/`);
    return paths.some(pattern => !pattern.startsWith("!") && match(pattern))
        && !paths.some(pattern => pattern.startsWith("!") && match(pattern.slice(1)));
}

const fixtures = [
    ["_reusable-unit-tests.yml", "Upload unit artifacts", ".ai-tmp/unit-gate", ["unit-summary.json", "test-results.json", "format.log", "cases.abc/tests-swift-testing.xml"], []],
    ["ci.yml", "Upload Xcode build artifacts", ".ai-tmp/xcode-build", ["xcode-summary.json", "xcode-build-Debug.log"], ["DerivedData/Build/Products/Debug/VoidDisplay.app/Contents/MacOS/VoidDisplay", "DerivedData/SourcePackages/checkouts/package/file.swift"]],
    ["ci.yml", "Upload release smoke artifacts", ".ai-tmp/release-check-arm64", ["release-smoke-summary.json", "xcode-release-build.log"], ["DerivedData/Build/Products/Release/VoidDisplay.app/Contents/MacOS/VoidDisplay"]],
    ["ci.yml", "Upload release smoke artifacts", ".ai-tmp/release-check-intel64", ["release-smoke-summary.json", "xcode-release-build.log"], ["DerivedData/Build/Products/Release/VoidDisplay.app/Contents/MacOS/VoidDisplay"], "release_build_check_intel64"],
    ["_reusable-ui-smoke-tests.yml", "Upload UI smoke artifacts", ".ai-tmp/ci-ui-smoke", ["ui-smoke-summary.json", "ui-test-report.md", "runs/selector/invocation.1/attempt-1/XcodeTests.xcresult/Data/data.0"], ["DerivedData/Build/Products/Debug/VoidDisplay.app/Contents/MacOS/VoidDisplay", "DerivedData/SourcePackages/checkouts/package/file.swift", "DerivedData/ModuleCache.noindex/cache.pcm"]],
    ["nightly.yml", "Upload core regression artifacts", ".ai-tmp/nightly-core-regression", [
        "completed", "full-regression-summary.json", "full-regression-checkpoint.json", "unit-receipt.json",
        "lanes/static.log", "lanes/unit.log.seconds", "unit/test-results.json", "unit/coverage.json",
        "unit/cases.abc/tests-swift-testing.xml", "unit/cases.abc/discovered.txt", "unit/cases.abc/coverage-modules.txt", "unit/cases.abc/go-stderr.log",
        "unit/cases.abc/swift-test.log", "static-workspace/static/run/evidence.log", "static-workspace/release-fixtures.json"
    ], [
        "static-workspace/xcode-runner-failure-summary/bin/jq", "static-workspace/xcode-runner-xcconfig/bin/codesign",
        "static-workspace/swiftlint-cache/cache", "unit/cases.abc/discovery-123.profraw"
    ]],
    ["nightly.yml", "Upload full UI artifacts", ".ai-tmp/nightly-full-ui", ["test/ui-smoke-summary.json", "test/ui-test-report.json", "test/runs/key/invocation.1/attempt-1/XcodeTests.xcresult/Data/data.0"], ["DerivedData/ModuleCache.noindex/cache.pcm", "DerivedData/Build/Products/Debug/VoidDisplay.app/Contents/MacOS/VoidDisplay"]]
];
for (const [workflow, step, root, retained, omitted, job] of fixtures) {
    const paths = uploadPaths(workflow, step, job);
    for (const local of ["signed-runtime/current/VoidDisplay.app", "candidate/run/report.json", "candidate/browser/data"]) {
        assert.ok(!selected(paths, ".ai-tmp/" + local), `${step} leaked local data`);
    }
    for (const file of retained) assert.ok(selected(paths, `${root}/${file}`), `${step} omitted diagnostic evidence: ${file}`);
    for (const file of omitted) assert.ok(!selected(paths, `${root}/${file}`), `${step} included disposable build files: ${file}`);
}
for (const name of ["ci.yml", "release.yml", "_reusable-unit-tests.yml", "_reusable-ui-smoke-tests.yml"]) {
    const source = readFileSync(new URL(`../../.github/workflows/${name}`, import.meta.url), "utf8");
    assert.doesNotMatch(source, /accept_candidate\.sh|build_signed_runtime\.sh|verify_display_host\.sh/);
}
const select = readFileSync(new URL("../../.github/actions/xcode-select/action.yml", import.meta.url), "utf8");
const unit = readFileSync(new URL("../../.github/workflows/_reusable-unit-tests.yml", import.meta.url), "utf8");
const sdk = select.match(/^        key: (.+)$/m)?.[1];
const swift = unit.match(/^          key: (swiftpm-unit-.+)$/m)?.[1];
const prefixes = unit.match(/^          restore-keys: \|\n((?:            .+\n)+)/m)?.[1].trim().split(/\s*\n\s*/);
assert.equal(prefixes?.length, 1);
assert.ok(swift.startsWith(prefixes[0]));
assert.ok(prefixes[0].includes("scripts/ci/fixtures/result-identity/Package.swift"));
assert.ok(swift.slice(prefixes[0].length).includes("scripts/ci/fixtures/result-identity/Tests/**"));
for (const key of [sdk, prefixes[0]]) {
    for (const input of ["runner.os", "runner.arch", "xcode_cache_suffix", "Package.swift", "**/Package.resolved", "mise.lock"]) {
        assert.ok(key.includes(input), `Cache key must distinguish ${input}`);
    }
}
assert.deepEqual(select.match(/(?<=inputs\.derived_data_path \}\}\/)[^\n]+/g), ["ModuleCache.noindex", "SDKExplicitPrecompiledModules"]);
assert.doesNotMatch(select, /restore-keys:/);
assert.match(unit, /unit\.sh" --qualify-results/);
const nightly = readFileSync(new URL("../../.github/workflows/nightly.yml", import.meta.url), "utf8");
assert.match(nightly, /path: \.ai-tmp\/test-evidence\/coverage\/all-targets\n/);
assert.match(nightly, /key: (coverage-all-targets-.+?github\.ref_name \}\}-).+\n +restore-keys: \1\n/);
process.stdout.write("CI artifact path fixtures passed.\n");
