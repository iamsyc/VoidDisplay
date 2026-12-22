#!/usr/bin/env node

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";

const workflowURL = new URL("../../.github/workflows/ci.yml", import.meta.url);
const workflow = await readFile(workflowURL, "utf8");
const lines = workflow.split(/\r?\n/);
const marker = "<!-- ci-summary-marker -->";
const leadingSpaces = (line) => line.length - line.trimStart().length;
const readScriptBlock = (scriptIndex) => {
  const scriptIndent = leadingSpaces(lines[scriptIndex]) + 2;
  const scriptLines = [];

  for (let index = scriptIndex + 1; index < lines.length; index += 1) {
    const line = lines[index];
    if (line.trim().length === 0) {
      scriptLines.push("");
      continue;
    }
    if (leadingSpaces(line) < scriptIndent) {
      break;
    }
    scriptLines.push(line.slice(scriptIndent));
  }

  return scriptLines.join("\n");
};

const jobs = Object.fromEntries(workflow.split(/^  (?=\w+:$)/m).slice(1)
  .map(block => [block.split(":")[0], block]));
const linuxJobs = new Set(["classify_changes", "dependency_review", "ci_gate", "ci_summary"]);
for (const [name, job] of Object.entries(jobs)) {
  const runner = job.match(/^    runs-on: (.+)$/m)?.[1];
  if (runner || linuxJobs.has(name)) assert.equal(runner, linuxJobs.has(name) ? "ubuntu-24.04" : "xcode-27", name);
}
assert.match(jobs.classify_changes, /if: steps\.classify\.outputs\.docs_only == 'true'[\s\S]*static_docs\.sh/);
assert.match(jobs.script_static_checks, /if: .*outputs\.requires_static == 'true'/);
assert.match(jobs.ci_summary, /^    continue-on-error: true$/m);
assert.doesNotMatch(jobs.ci_gate, /^    continue-on-error:/m);
assert.match(jobs.ci_gate, /id: render\s+continue-on-error: true/);
for (const job of ["script_static_checks", "unit_tests", "xcode_build", "ui_smoke_tests",
  "release_build_check_arm64", "release_build_check_intel64", "dependency_review"]) {
  assert.match(jobs[job], /^      - classify_changes$/m);
  assert.doesNotMatch(jobs[job], /^      - script_static_checks$/m);
  assert.ok(jobs.ci_gate.includes("      - " + job + "\n"), job);
}
assert.match(jobs.ci_gate, /if: always\(\)/);
assert.doesNotMatch(jobs.ci_gate + jobs.ci_summary, /actions\/checkout/);
assert.doesNotMatch(jobs.ci_gate, /: write/);
assert.match(jobs.ci_summary, /always\(\).*github.event_name == 'pull_request'/);
assert.match(jobs.ci_summary, /needs\.ci_gate\.outputs\.summary/);
for (const file of ["nightly.yml", "ui-smoke-dispatch.yml"]) {
  const source = await readFile(new URL(file, workflowURL), "utf8");
  assert.doesNotMatch(source, /^  (?:nightly|ui_smoke)_summary:/m);
  if (file === "nightly.yml") {
    for (const name of ["core_regression", "full_ui_tests", "release_dry_run"]) {
      const job = source.split("  " + name + ":\n")[1].split(/^  \w+:/m)[0];
      assert.match(job, /if: always\(\)[\s\S]*job\.status[\s\S]*GITHUB_STEP_SUMMARY/);
    }
  }
}
const ui = await readFile(new URL("_reusable-ui-smoke-tests.yml", workflowURL), "utf8");
assert.doesNotMatch(ui, /continue-on-error: true/);
assert.match(ui, /Write UI smoke summary\s+if: always\(\)[\s\S]*ui-test-report\.md[\s\S]*GITHUB_STEP_SUMMARY/);

const enforceIndex = lines.findIndex(line => line.trim() === "id: enforce");
assert.ok(enforceIndex > 0);
const enforce = readScriptBlock(lines.findIndex((line, i) =>
  i > enforceIndex && line.trim() === "run: |"));
assert.match(enforce, /check_required/);
function gate(overrides) {
  const env = {
    HOME: process.env.HOME,
    CLASSIFY_RESULT: "success", EVENT_NAME: "push",
    REQUIRES_STATIC: "true", SCRIPT_RESULT: "success",
    REQUIRES_UNIT: "true", UNIT_RESULT: "success",
    REQUIRES_XCODE_BUILD: "true", XCODE_RESULT: "success",
    REQUIRES_UI_SMOKE: "true", UI_RESULT: "success",
    REQUIRES_DEPENDENCY_REVIEW: "false", DEPENDENCY_RESULT: "skipped",
    REQUIRES_RELEASE_SMOKE: "true", RELEASE_ARM64_RESULT: "success", RELEASE_INTEL64_RESULT: "success",
    ...overrides,
  };
  for (const [, key] of jobs.ci_gate.matchAll(/^      ([A-Z0-9_]+):/gm)) env[key] ??= "";
  const run = spawnSync("/bin/bash", ["--noprofile", "--norc", "-c", enforce], {env, encoding: "utf8"});
  assert.equal(run.stderr, "");
  return run.status;
}
assert.equal(gate({}), 0);
for (const key of ["CLASSIFY_RESULT", "SCRIPT_RESULT", "UNIT_RESULT", "XCODE_RESULT", "UI_RESULT",
  "RELEASE_ARM64_RESULT", "RELEASE_INTEL64_RESULT"]) {
  for (const state of ["skipped", "failure", "cancelled"]) assert.equal(gate({[key]: state}), 1, key);
}
assert.equal(gate({REQUIRES_UI_SMOKE: ""}), 1);
const pr = {EVENT_NAME: "pull_request", RELEASE_INTEL64_RESULT: "skipped"};
assert.equal(gate(pr), 0);
const docs = {...pr, DOCS_ONLY: "true", REQUIRES_STATIC: "false", SCRIPT_RESULT: "skipped",
  REQUIRES_UNIT: "false", UNIT_RESULT: "skipped", REQUIRES_XCODE_BUILD: "false", XCODE_RESULT: "skipped",
  REQUIRES_UI_SMOKE: "false", UI_RESULT: "skipped", REQUIRES_RELEASE_SMOKE: "false", RELEASE_ARM64_RESULT: "skipped"};
assert.equal(gate(docs), 0);
assert.equal(gate({...docs, CLASSIFY_RESULT: "failure"}), 1);
assert.equal(gate({...docs, REQUIRES_STATIC: "true"}), 1);
assert.equal(gate({...pr, REQUIRES_DEPENDENCY_REVIEW: "true"}), 1);
assert.equal(gate({...pr, REQUIRES_UNIT: "false", UNIT_RESULT: "skipped"}), 0);

const scripts = lines.flatMap((line, i) => line.trim() === "script: |" ? [readScriptBlock(i)] : []);
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
function inline(match) {
  const blocks = scripts.filter(text => text.includes(match));
  assert.equal(blocks.length, 1, match);
  return new AsyncFunction("core", "github", "context", "process", blocks[0]);
}
const render = inline("core.summary.addRaw");
const publish = inline(marker);

const runFixture = async ({ gateResult, hasExistingComment, eventName = "pull_request" }) => {
  const env = {GATE_RESULT: gateResult, RUN_URL: "https://example.invalid/actions/runs/1",
    UNIT_JAVASCRIPT_TEST_COUNT: "19", UI_REASON: "runner_bootstrap_failure"};
  const commentCalls = [];
  let summaryWrites = 0;
  const summary = {
    addRaw(body) {
      assert.match(body, /## CI Summary/);
      return this;
    },
    async write() {
      summaryWrites += 1;
    },
  };
  const core = {
    summary,
    setOutput(name, body) {
      assert.equal(name, "body");
      assert.ok(body.includes("JavaScript tests: 19") && body.includes("| CI Gate | " + gateResult));
      assert.ok(body.includes("runner_bootstrap_failure"));
      env.CI_SUMMARY = body;
    },
    warning(message) {
      throw new Error(message);
    },
  };
  const listComments = () => {};
  const github = {
    paginate: async (operation, parameters) => {
      assert.equal(operation, listComments);
      assert.equal(parameters.issue_number, 123);
      return hasExistingComment
        ? [{ id: 7, user: { type: "Bot" }, body: marker }]
        : [];
    },
    rest: {
      issues: {
        listComments,
        async updateComment(parameters) {
          assert.equal(parameters.comment_id, 7);
          assert.equal(parameters.body, marker + "\n" + env.CI_SUMMARY);
          commentCalls.push("update");
        },
        async createComment(parameters) {
          assert.equal(parameters.issue_number, 123);
          assert.equal(parameters.body, marker + "\n" + env.CI_SUMMARY);
          commentCalls.push("create");
        },
      },
    },
  };
  const context = {
    eventName,
    payload: { pull_request: { number: 123 } },
    repo: { owner: "iamsyc", repo: "VoidDisplay" },
  };

  await render(core, undefined, context, {env});
  assert.ok(env.CI_SUMMARY);
  if (eventName === "pull_request") await publish(core, github, context, {env});
  else assert.match(env.CI_SUMMARY, /intel64=/);
  assert.equal(summaryWrites, 1);
  return commentCalls;
};

const fixtures = [
  { gateResult: "success", eventName: "push", expectedCalls: [] },
  { gateResult: "success", hasExistingComment: false, expectedCalls: [] },
  { gateResult: "failure", hasExistingComment: false, expectedCalls: ["create"] },
  { gateResult: "success", hasExistingComment: true, expectedCalls: ["update"] },
  { gateResult: "failure", hasExistingComment: true, expectedCalls: ["update"] },
];

for (const fixture of fixtures) {
  const actualCalls = await runFixture(fixture);
  assert.deepEqual(
    actualCalls,
    fixture.expectedCalls,
    `Unexpected comment calls for gate=${fixture.gateResult}, existing=${fixture.hasExistingComment}.`,
  );
}

process.stdout.write("CI summary comment policy fixtures passed.\n");
