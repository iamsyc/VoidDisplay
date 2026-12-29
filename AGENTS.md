# VoidDisplay agent rules

## Git and delivery

- Use `git-commit` for Git operations and `gh-pr-merge` for GitHub PRs when available. Use matching installed Waza skills for other tasks. Apply the project rules below.
- Unless the user specifies otherwise, create a `codex/*` branch from the current branch for code changes. Work on `main` only by explicit request. Analysis alone needs no branch or commit.
- Commit only when authorized for this task. “完成后提 PR” authorizes the necessary commit and push, then stops at a new draft or existing PR. Merge only on explicit request.
- When the user requests linear `main` history, update the branch against the latest `main` before opening or merging the PR. Land a single commit without a merge commit. Prefer squash, otherwise use rebase merge with a single commit.
- For releases, report `main` CI, the Release workflow and public asset verification separately. Confirm requested workflows succeeded, the tag points to the target commit, every advertised architecture was downloaded and verified, and requested branch cleanup is complete.

## Development

- Build with Xcode 27.2 and Swift 6.4 in Swift 6 language mode for all targets. Keep macOS 15.6 as the deployment target unless the user requests otherwise. Prefer modern, nondeprecated APIs available on that target.
- Fix root causes with minimal added complexity. Verify callers and consolidate duplicate checks at one boundary. Add compatibility paths only for a concrete user requirement, external caller, migration or release need. Document the caller, rationale, removal condition and verification impact.
- Verify and update localization for app-facing changes. Include any resulting Xcode edits to `Localizable.xcstrings` in the same commit. Policy and workflow docs, logs and diagnostics are exempt.

## Local verification

Use repository wrappers. Build affected targets, update affected tests and scope checks to changed behavior and dependencies. Check script and documentation contracts directly. Required local builds and tests must have zero compile errors and warnings. Report missing evidence and environment blockers separately.

- **Small product changes** require targeted tests and a host Debug build. For narrow, low-risk UI impact, avoid the full `HomeSmokeTests` suite. Use the build or a focused UI selector for UI verification.
  - `scripts/ci/unit.sh --filter '<test-filter>'`
  - `scripts/ci/xcode.sh --action build --configuration Debug --destination "platform=macOS,arch=$(uname -m)"`
- **UI-test-only changes** require one Debug build-for-testing and the affected selectors via the UI wrapper. Use either entry point once.
  - `scripts/ci/ui_smoke.sh --only-testing '<test-identifier>' --destination "platform=macOS,arch=$(uname -m)"`
  - `scripts/dev/validate.sh --ui-selector '<test-identifier>'`
- **Broader non-UI changes** require the affected suites. Swift filters select only the requested tests. Reserve `scripts/dev/validate.sh --skip-ui-smoke` for an explicit comprehensive check. Neither concurrency nor test infrastructure alone requires a full suite.
- **Release candidates** use `scripts/dev/accept_candidate.sh` once, including full UI and instrumented unit tests. Do not precede it with full regression, coverage or UI runs. Run manual stress tests only to investigate a specific issue.
- **Standalone full regression** requires an explicit request and a host supporting the release targets. Run `scripts/ci/full_regression.sh --destination "platform=macOS,arch=$(uname -m)"`.
- Preserve the first failure, diagnose and fix it, then rerun only affected selectors. Reuse completed checks while tracked files remain unchanged, including for a later commit-only request.

### Signed app acceptance

- For permission-sensitive real-app checks, run `scripts/dev/build_signed_runtime.sh` and launch the exact `app_path` from `signed-runtime-summary.json`. An Xcode Personal Team `Apple Development` identity suffices. Keep this build out of CI, Release and public distribution.
- Missing development identity is an environment failure. Do not substitute an unsigned or ad hoc build or infer privacy behavior from signing-disabled validation.

## Remote CI

- Report local checks and remote CI independently. Share repository scripts, keeping host scope and destination local. Use `.github/workflows/ci.yml` and its reusable workflows for runner setup, change classification, matrices, artifacts and coverage. Never weaken CI to match a local machine.
- For authorized merges, follow all checks required by repository rulesets and the live PR to completion. Distinguish runner queue and build time from local work. Report failures, skips, cancellations and environment failures separately.
- Include Nightly, CodeQL, Release and manual runs only when required by the task or delivery policy.

## Display and test safety

- Never test virtual display scaling below 100% (1×). Apply the floor to native, preferred and optional modes in models, automated tests, probes and manual sessions.
- Isolate app permission requests under test with providers, mocks or stubs. Reject tests that can block on avoidable privacy or input-method prompts, including screen recording, microphone, camera and keyboard access.
- UI automation permissions (Automation, Accessibility, Input Monitoring or administrator approval) are harness prerequisites. Classify missing or delayed authorization causing failures, stalls or timeouts as environment failures, separately from product or test defects.
- Inject `SharingPortPreferenceKeys.preferredPort` via `-sharing.preferredPort <port>` in UI tests. Never write it through a hard-coded suite name.

## Tools and workspace

- For parallel local Debug builds, keep the checkout basename identical across Git worktrees (for example, `agent-a/VoidDisplay` and `agent-b/VoidDisplay`). Swift uses it for the local package name. Run the default Debug wrapper in each worktree to share compilation results while keeping DerivedData separate.
- Keep temporary files, artifacts and verbose logs in isolated `.ai-tmp/` subdirectories unless explicitly directed otherwise. Report concise summaries.
- Use raw `xcodebuild` only for targeted diagnostics or capabilities missing from the wrappers.
- Reserve Xcode MCP for IDE context, project graph operations, targeted diagnostics or tests, and previews or snippets hard to reproduce in shell. Scope by path, pattern or test ID. On transport, XPC or timeout errors, switch to equivalent shell checks.

## Plans and reviews

- Plan for agent execution unless assigned to a human. Describe ordering, waits, verification and external blockers. Resolve ambiguity from repository context when safe. Ask only about material differences in scope, risk, external writes or behavior.
- Recommend an execution mode only when useful after a non-implementation answer. Omit it for verification, handoff, commits and process, prompt or repository policy discussions.
- For review findings, identify the root cause and a bounded fix. Discuss structural refactoring only when it changes scope, benefits, risk or verification. Give a minimal alternative only on request or when needed for a decision.
