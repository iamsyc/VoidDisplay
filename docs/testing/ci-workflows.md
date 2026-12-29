# CI Workflows

## Overview

[CI](../../.github/workflows/ci.yml) classifies changes and aggregates required jobs into `ci-gate`. It calls the reusable [unit](../../.github/workflows/_reusable-unit-tests.yml) and [UI](../../.github/workflows/_reusable-ui-smoke-tests.yml) workflows. [Manual UI smoke](../../.github/workflows/ui-smoke-dispatch.yml) uses the same UI workflow. [Nightly](../../.github/workflows/nightly.yml), [Release](../../.github/workflows/release.yml) and [CodeQL](../../.github/workflows/codeql.yml) produce separate results.

[Toolchain selection](../../scripts/lib/xcode.sh) checks `DEVELOPER_DIR` first, then the configured Xcode installation paths. By default it requires Xcode 27.2 and Swift 6.4. Local scripts set `DEVELOPER_DIR` for their process. Use `EXPECTED_XCODE_VERSION_PREFIX` and `EXPECTED_SWIFT_VERSION_PREFIX` only for an intentional temporary override.

CI runs classification, dependency review, Mac result verification, `ci-gate` and PR comments on `ubuntu-24.04`. External PRs use GitHub-hosted `xcode-27` for every Mac job. Trusted CI can run UI smoke in an isolated macOS desktop. Manual UI dispatch stays on GitHub-hosted macOS. Nightly, CodeQL and Release keep their own hosted runners and tool setup. Swift analysis remains opt-in.

### Trusted Mac checks

Only the repository owner's push to `main` or their same-repository PR targeting `main` can request isolated execution. Both the actor and the person requesting a rerun must be the owner. A private controller checks the public run, repository IDs, current ref and exact commit independently. A PR checks out the merge commit. A changed head or merge result invalidates the request. The public repository has no runner registration or controller token. See [GitHub's guidance on self-hosted runners](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners).

The checks in the Mac job name follow classification. `S` runs static checks, `C` includes static contract tests, `U` runs the qualified unit gate, `D` runs doctor and a Debug build, `A` and `I` run release smoke for arm64 and Intel with ad hoc signing, and `G` runs UI smoke. For `G`, the label carries the ordered JSON selectors with the common `VoidDisplayUITests` prefix removed. The empty suffix selects the complete target. The isolated job checks the executed plan and reports the test count and attempt. One disposable macOS VM runs the requested scripts in order. The controller validates the assigned runner, job and step conclusions before returning a [commit status](https://docs.github.com/en/rest/commits/statuses#create-a-commit-status). The read-only public job checks the owner, run ID, attempt, tested SHA and exact check list. The summary links to private evidence. No build products from this route are used to publish a release.

The cache restore rules for build artifacts apply to GitHub-hosted jobs. Isolated jobs start from a read-only baseline with the pinned toolchain. They discard the writable clone after one job. For isolated runs, include the controller wait, guest startup, sequential check steps and evidence upload in the critical path. Dependency review can overlap that work. Jobs with UI checks use a desktop clone logged in as an unprivileged test user. The host desktop and developer identity are never passed to the guest.

The controller accepts one job at a time. When the Mac is busy, memory pressure is elevated or the verified storage is unavailable, it can leave a request unclaimed. If there is no acknowledgement within 90 seconds, the same required checks run on GitHub-hosted macOS. Once accepted, a failed, cancelled, incomplete or timed-out run blocks the gate. Set the repository variable `VOIDDISPLAY_HOSTED_ONLY` to `true` before starting a new workflow to force hosted execution. A retry of an already classified job can reuse the original plan. Keep the controller offline for a retry if necessary.

On a provisioned Mac, `vd-ci status` reports the guest configuration and storage use. From a trusted checkout, `vd-ci local U` snapshots the working files for an isolated unit run without pushing them to GitHub. Use `vd-ci local U --filter '<test-filter>'` for a targeted run. Use `vd-ci local G` for the complete UI target or `vd-ci local G --filter VoidDisplayUITests/HomeSmokeTests/testHomeCoreJourney` for one journey. The command prints the local evidence directory. These local runs never post a commit status.

The pinned actionlint version does not yet recognize `xcode-27`. `.github/actionlint.yaml` adds this exact hosted label to its inventory through the linter's `self-hosted-runner.labels` configuration key. Changes to this configuration trigger main CI; other unknown labels still fail validation.

CI release smoke, Nightly dry runs and Release builds use arm64 hosts for both targets. The scripts receive `--arch arm64 --label arm64` or `--arch x86_64 --label intel64`. The Intel path cross-compiles the app and relay, thins WebRTC and verifies each bundled executable. Testing on Intel hardware requires a separate run.

Local command selection and environment-failure handling are documented in [Testing Strategy](./testing-strategy.md). This document covers workflow-side orchestration and release evidence.

## CodeQL Coverage

[The CodeQL matrix](../../.github/workflows/codeql.yml) selects Go on eligible pushes to `main`, weekly runs and manual dispatch. A manual run with `scan_swift=true` adds Swift. The default is `false`. The [upstream build-tracing issue](https://github.com/github/codeql/issues/22742#issuecomment-5949040893) records the reason for the manual Swift check. Check the [supported language matrix](https://codeql.github.com/docs/codeql-overview/supported-languages-and-frameworks/) before changing the workflow.

The Go job always writes a coverage summary, including when the job fails. It distinguishes Swift scanning that was not run from a requested manual Swift run. A successful Go job provides Go coverage only. Swift security scanning remains an explicit evidence gap until an actual Swift analysis and upload succeeds.

Restore automatic Swift scanning only after:

1. Upstream officially supports Swift 6.4 with Xcode 27.
2. A manual run on the repository's current target commit completes Swift database creation, analysis, and result upload successfully.
3. The automatic language matrix includes Swift again, the manual-only restriction is removed, and this coverage record is updated.

## Dependency Maintenance

[Dependabot configuration](../../.github/dependabot.yml) sets the version-update pull request limit to zero for GitHub Actions, Swift and Go. Review routine upgrades during the maintenance windows below. Verify alerts and security updates in repository settings and handle security updates promptly.

Routine dependency maintenance runs during the first week of January, April, July, and October. Each window keeps at most three dependency pull requests open at once:

- GitHub Actions updates, with every action pinned to a full commit SHA and followed by its release tag in a comment.
- Swift package updates, including native WebRTC packaging validation from a cold dependency state.
- Relay Go module updates, with the related Pion modules upgraded as one coordinated dependency set.

Major updates require an explicit upstream release-note and compatibility review. Dependency pull requests are never auto-merged. Swift dependency validation must not reuse `SourcePackages` across lock-file changes. Changes that affect actions, CodeQL, Nightly, or Release workflows also require the corresponding remote workflow evidence before delivery.

## Branch Protection Gate

The intended required check for `main` is `ci-gate`. Check the active rulesets and the live PR checks for the enforced requirements. A push to `main` starts CI only when it matches the workflow's path filters.

Gate behavior:

- Documentation-only changes run [signed acceptance documentation checks](../../scripts/ci/static_docs.sh) during classification on Ubuntu. Missing instructions fail classification and block `ci-gate`. No macOS job is requested. Both sides of a rename or copy must be documentation, and code paths take precedence over overlapping documentation patterns.
- All other changes retain the full static checks, including the same documentation checks. CodeQL configuration, Dependabot configuration, Swift lint/format configuration and static-check fixtures do not require app compilation or UI automation.
- PRs with unit-test changes run the SwiftPM, browser JavaScript, and Go unit gate. Product code, dependency manifests, unknown paths, and scripts that affect runtime validation also require an Xcode Debug build.
- Changes confined to UI tests use the affected selectors and their shared Debug test build. They skip the standalone Debug and unit jobs.
- PRs with UI-relevant changes, dependency changes, unknown paths, and runtime validation scripts run one UI smoke job. Its selectors execute serially and share one `build-for-testing` product directory. Independent workflow configuration mixed with product or test changes retains those changes' required gates.
- Release-relevant changes, dependency changes, and unknown paths in PRs targeting `main` run arm64 release smoke. Every non-documentation main push that triggers CI retains static, unit, Debug build, UI smoke, and both release architectures, so release recovery always consumes complete target evidence. Nightly and Release retain their full architecture coverage.
- PRs that change dependency manifests run Dependency Review and block high or critical dependency vulnerabilities.

[`classify.sh`](../../scripts/ci/classify.sh) runs the [classifier](../../scripts/ci/classify.mjs) against the [path categories](../../scripts/ci/classification-rules.json). It reads the NUL-delimited Git diff once and considers both names of a copy or rename. Missing revisions select the full set of checks. Candidate audits also inspect intermediate commits and the working tree.

After classification, dependency review can start independently. All required Mac jobs follow the trusted or hosted route above. `ci-gate` waits for all of them and fails on missing decisions or required checks that failed, were cancelled or were skipped. It writes the run summary on pushes and PRs. Rendering the summary and publishing the PR comment are best-effort. Only the separate PR comment job receives write access. Neither summary step checks out project code.

PR updates share a concurrency group and cancel the previous PR run. Main CI groups include the commit SHA and do not cancel running checks, so a later push cannot remove the exact-commit evidence awaited by Release.

PR jobs run scripts from the revision selected by the workflow checkout. Review changes to scripts and workflows alongside `script-static-checks`. CI checkouts disable credential persistence, and bootstrap steps keep `GITHUB_TOKEN` out of checked-out repository scripts.

## Build caches and test timing

- The [unit preparation step](../../scripts/ci/prepare_unit.sh) installs the locked unit tools while selecting the required Xcode and Swift versions on the same runner. Both checks must pass before it publishes `DEVELOPER_DIR` and the Xcode build number for the cache. It leaves the system default Xcode unchanged.
- The [unit wrapper](../../scripts/ci/unit.sh) runs and discovers tests with the checked-in `Package.resolved`. Resolve intentional dependency changes before running the gate. These SwiftPM tests skip IDE indexing. The driver groups changed Swift files into up to 3 batches per module to limit repeated parsing and plugin startup. Diagnostics, the separate identity probe, test discovery and coverage export remain enabled when requested.
- SwiftPM caches include the OS, runner architecture, Xcode version and build, package manifest, dependency lock files and tool lock. Only the source digest may change on a [prefix restore](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching#cache-key-matching).
- Debug and UI jobs use the same Xcode selection action. Its optional cache accepts only `ModuleCache.noindex` and `SDKExplicitPrecompiledModules` under the job's DerivedData path. It uses the exact project, toolchain and lock state. Package checkouts, app binaries, test products and test results stay out of this cache. Release packaging does not request it.
- The CI unit gate completes Go first to keep its linkers out of the Swift build. It then runs Swift and the browser suite alongside the Swift identity probe in a separate package. With the probe enabled, the main package uses at most seven concurrent build jobs. On hosts with seven or fewer active CPUs, the wrapper keeps SwiftPM’s default parallelism. The probe uses one build job and a separate SwiftPM scratch directory at `.build/result-identity`. The unit cache includes the fixture manifest in its compatibility prefix and its test sources in the source digest. SwiftPM checks for changes and executes both modules on every run. The probe writes new xUnit files outside the cache. A probe failure blocks the gate. `format.log` records the deliberate assertion failure and skip used to qualify the parser. Test discovery and xUnit parsing run independently and must agree before results are accepted.
- The full unit gate includes the five [state explorations](testing-strategy.md). The browser files run in one Node process with a fresh namespace per load. The checked-in integration inventory and Swift behavior list catch missing, repeated or skipped required cases. Fault injection and repeated performance comparisons run separately from routine CI.
- Use job start and finish times to separate execution from runner waits. For the path to `ci-gate`, add classification, the longest required validation job and the gate. Record queue delays separately. For the unit job, compare the `*.log.seconds` files in the artifact and use the case ledger to confirm the same tests ran.

## Static Gate

[The static gate](../../scripts/ci/static.sh) runs shell and workflow checks alongside project and UI source checks. Use `--contracts` to include the candidate fixtures and three more groups of checks. CI selects them for script changes and unclassified paths. Full regression includes them. Each group has a log under `$AI_TMP_DIR/static/`. The gate waits for every group and preserves the first failure within each group. The Actions summary shows elapsed seconds and exit codes. Hosted failures upload `static-logs`. Isolated jobs retain the same logs with their other evidence.

- Shell syntax, formatting, lint, helper-source paths, and the `ROOT_DIR` / `TOOL_ROOT` execution contract.
- `actionlint`, runner-label policy, 40-character action SHA pins, checkout credential isolation, PR token isolation, UI artifact synchronization, and release gate timeout budgeting.
- Xcode project layout, relay build-phase inputs, unsigned local test builds, and SwiftPM/Xcode diagnostic scanner fixtures.
- Bootstrap profile, change-classification, native SwiftPM filter, release-target eligibility, release CI provenance and main ancestry, CI concurrency, and artifact-selection fixtures.
- Swift format and lint, release-helper type checking, browser JavaScript syntax, product source-file size limits, interface dependency boundaries and the UI-test keyboard-input prohibition.
- Source fingerprints, regression checkpoints, parallel execution, coverage evidence, UI session locking and test-result reuse.

Pin every external action to a full 40-character commit SHA and include its release tag in a comment. See the checkout steps in [CI](../../.github/workflows/ci.yml) for examples.

## Release Verification

Release builds are ad hoc signed only. They are not Developer ID signed, notarized, stapled, or certified by Apple.

Release runs target resolution and the CI wait on `ubuntu-24.04`. It requests GitHub-hosted macOS runners for DMG builds and publication only after the target qualifies and its CI gate passes.

The resolver checks the target SHA and main ancestry, then reads version and build metadata through the GitHub contents API before checking out target code. An unchanged version with an existing tag skips release immediately. A version change requires an increased build number and cannot replace a tag at another commit. Recovery dispatch skips an existing release before reading build metadata. Otherwise, its input tag must match the selected target's version.

Only an eligible target waits for `ci.yml` triggered by a push to `main` on that exact SHA. Release selects the newest matching workflow run, waits for it to finish, and requires its latest `ci-gate` job to succeed. PR checks, other workflows, and generic commit statuses cannot supply release evidence. Missing or pending runs are polled within the bounded wait; failed, cancelled, absent, or inaccessible gate results stop the release and write a JSON summary with the selected run and job IDs.

After CI succeeds, the gate reads current `main` again and requires the target to remain its tip or ancestor. A rollback during the CI wait therefore revokes release eligibility. Build and publish jobs consume the resolver's validated tag, SHA, version, and build number after this gate passes. There is no separate post-gate metadata preparation job.

### CI Diagnostic Artifacts

Ordinary Debug and Release smoke jobs upload their logs and JSON summaries while excluding DerivedData. UI jobs retain invocation logs, timing reports, and complete `.xcresult` bundles, while excluding reusable build products and dependency caches. These uploads are diagnostic evidence; formal packages remain in the Release asset flow. Artifact-selection fixtures exercise both retained evidence and excluded build paths.

### Trusted Tool And Target Roots

Release jobs use two checkouts:

- `TOOL_ROOT` is the workflow commit at `github.sha`. Release scripts, bootstrap configuration, and the DMG template come from this checkout.
- `ROOT_DIR` is the resolved release target under `release-target`. Product source, project metadata, and the app build come from this checkout.

Every workflow script runs from `TOOL_ROOT` and receives both roots explicitly. A project-managed tool that uses repository configuration must be resolved against `TOOL_ROOT` before `xcodebuild` starts, then passed into Xcode as an absolute path. When mise is available, release smoke resolves Go with `mise -C "$TOOL_ROOT" which go` and passes `GO_BIN` into the `Build Relay` phase. This prevents tool shims from searching the release target for configuration that the Xcode script sandbox cannot read.

Checkpoint resume and Xcode test-product reuse require `ROOT_DIR` and `TOOL_ROOT` to resolve to the same checkout, so the source fingerprint covers the scripts that produced the evidence. Split roots remain limited to release scripts, which do not reuse those artifacts.

### DMG Template Maintenance

`scripts/release/assets/VoidDisplay-template.dmg` is the source of truth for the Finder layout. `create_dmg.sh` converts the template to a writable image, resizes it, validates its contents, replaces the empty app placeholder, and compresses the result.

The template must contain:

- Volume name `VoidDisplay`.
- `.DS_Store` with the Finder layout.
- `.background/background.png`.
- An `Applications` symlink whose target is `/Applications`.
- An empty `VoidDisplay.app` directory used as the app placeholder.

The release path does not generate the background or Finder layout. Change the template only as an explicit maintenance task. Work on a copy under `.ai-tmp/`, preserve the required entries, replace the versioned template after reviewing the mounted layout, then run `scripts/ci/static.sh` and a host-architecture release build plus `scripts/release/verify.sh`. Main CI and the Release workflow provide the final dual-architecture evidence.

### Published assets

For each label (`arm64`, `intel64`), expect the following files under the published tag. Substitute the tag for `vX.Y.Z` and the architecture label for `<label>`.

- `VoidDisplay-vX.Y.Z-<label>.dmg`
- `VoidDisplay-vX.Y.Z-<label>.dmg.sha256`
- `VoidDisplay-vX.Y.Z-<label>.dmg.spdx.json`
- `VoidDisplay-vX.Y.Z-<label>.dmg.summary.json`
- `VoidDisplay-vX.Y.Z-<label>.verify-summary.json`

Replace `vX.Y.Z` with the release tag. Keep the downloaded files intact. Run both checks in a separate directory because `verify.sh` writes a new verification summary for each architecture.

```sh
tag=vX.Y.Z
mkdir -p .ai-tmp/release-readback
release_dir="$(mktemp -d ".ai-tmp/release-readback/$tag.XXXXXX")"
gh release download "$tag" --repo iamsyc/VoidDisplay --dir "$release_dir"
mkdir "$release_dir/local"
cp "$release_dir"/*.dmg* "$release_dir/local/"

scripts/release/verify.sh \
  --assets-dir "$release_dir/local" \
  --tag "$tag" \
  --label arm64 \
  --arch arm64 \
  --repository iamsyc/VoidDisplay \
  --require-attestation true

scripts/release/verify.sh \
  --assets-dir "$release_dir/local" \
  --tag "$tag" \
  --label intel64 \
  --arch x86_64 \
  --repository iamsyc/VoidDisplay \
  --require-attestation true
```

`verify.sh` checks checksum, DMG mountability, bundle id, version, architecture, ad hoc codesign, SBOM JSON, and GitHub attestation when requested.

### Stable Release Completion

Before reporting a stable release as complete:

1. Confirm the target commit has a successful `ci-gate` from its `ci.yml` main push run and remains on `main`.
2. Wait for the Release workflow to finish successfully, including both architecture builds and `publish-github-release`.
3. Confirm the public release is neither a draft nor a prerelease, and resolve the release tag to the target commit.
4. Confirm the public asset list contains the DMG, checksum, SPDX SBOM, build summary, and verification summary for arm64 and Intel.
5. Download the public assets into a fresh directory and run both verification commands above with attestations required.
6. Confirm the source PR is merged. When cleanup was requested, remove the local and remote topic branches.
7. Confirm the local worktree is clean and `git rev-list --left-right --count main...origin/main` reports `0 0`.

Report local verification, main CI, the Release workflow, and public asset readback separately. GitHub-hosted runners build and publish the release packages. Local release builds provide diagnostics or reproduction evidence and are not uploaded.

## Nightly

Nightly runs core regression, the full serial `VoidDisplayUITests` target and a dual-architecture release dry run. The core lane calls `scripts/ci/full_regression.sh --skip-ui-tests --skip-xcode-preflight --skip-release-smoke`. The same single run collects Swift coverage, checks JavaScript and enables the Go race detector. The coverage step verifies the unit artifacts and reports the LLVM export. The UI lane owns Debug compilation. The release lane builds arm64 and Intel. The UI lane reuses the same DerivedData with `test-without-building`. It covers the complete UI target, including suites outside `HomeSmokeTests`, and retains one sequential full-suite signal for order and shared-state regressions.

PR UI smoke uses one runner and derives selectors from changed paths through `scripts/lib/ui_test_selection.mjs`. It includes the Home core journey, mapped feature suites, and the complete test class in each changed UI test file. Files with multiple classes select the full target. Shared runtime, Foundation, build scripts, dependency manifests, helpers, deleted tests and unmapped code select the full UI target. All selectors run in one `xcodebuild` invocation. Nightly always runs the complete target through the same UI wrapper.

The UI artifact includes per-case timing, launch counts, named phases and focused rerun commands. The unit job exports the merged profile against every discovered Swift test bundle in one LLVM invocation. SwiftPM 6.4's default JSON only includes the first test product. Coverage records module line, function and region metrics and uncovered source locations in the job summary. The `coverage-all-targets-` cache isolates these reports from the old partial baseline. Comparison starts with the previous successful report on the same branch and scope. The first report has no baseline. No global coverage percentage gate is imposed.

Each Nightly job writes its result directly to the workflow summary, including a separate result for each release architecture. Manual UI runs publish the status, attempt, log and case report from the reusable UI job. These summaries use the runner already executing the check.

Nightly retains artifacts for 7 days. The core regression upload includes completion markers, checkpoints, summaries, execution logs, the release fixture record, the test ledger and the coverage export. Temporary fixture executables, lint caches and the raw profiles created by test discovery stay on the runner.

Each required lifecycle and concurrency case runs once in the unit suite. Stress testing is manual and requires a specific investigation and an explicit `scripts/ci/stability.sh --iterations <count>` (1–100).

The current testing layers and local scope rules are documented in [Testing Strategy](./testing-strategy.md).

## Local acceptance and published delivery

`scripts/dev/accept_candidate.sh` runs locally. GitHub never waits for it or receives the signed app or desktop reports. The PR and main jobs run the Swift result-format fixture on the selected Xcode and Swift toolchain. A runner without an interactive, usable desktop reports a setup failure. The UI target uses isolated providers and the `.ui-app` identifier.

After a requested release, use `scripts/dev/check_release_evidence.sh --tag vX.Y.Z --target <commit>`. This read-only check separates the latest main push CI for that SHA, the actual publishing run and attempt (including both architecture jobs), the public tag and the two fresh downloads. The publishing job records the SHA-256 of all ten files before creating the tag. The command checks each public download against that exact publishing attempt and retains the existing attestation requirement. A missing or mismatched digest leaves delivery unverified. A skipped publish job cannot stand in for the original publication. Recovery may run on newer main code while publishing the older target. Report an unverified delivery when the release exists but any download or provenance check is incomplete. The JSON record is under `.ai-tmp/release-readback/`. Without `--tag` the script resolves the earlier stable release used to plan local acceptance.
