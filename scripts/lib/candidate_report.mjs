import {execFileSync} from "node:child_process";
import {createHash, randomUUID} from "node:crypto";
import {existsSync, mkdirSync, readFileSync, realpathSync, writeFileSync, appendFileSync} from "node:fs";
import {fileURLToPath} from "node:url";
import {isDeepStrictEqual as equal} from "node:util";
import {behavior, core, integration, hardware, desktop, desktopSafety, reconcile, scope, attemptVerdict} from "./verification.mjs";
import {safetyCases, unitCaseKey, unitConflict} from "./test_results.mjs";
import {uiConflict, uiMethods, validUIResults} from "./ui_test_report.mjs";
import {releaseBase} from "./release_evidence.mjs";

const json = path => { try { return JSON.parse(readFileSync(path,"utf8")); } catch { return null; } };
const save = (path, value) => writeFileSync(path, JSON.stringify(value,null,2)+"\n");
const sha = value => createHash("sha256").update(value).digest("hex");
const tool = (file,...args) => execFileSync(file,args,{encoding:"utf8",timeout:60000}).trim();
const version = (...args) => { try { return tool(...args); } catch { return null; } };
const full = "VoidDisplayUITests";
const evidenceRoot = ".ai-tmp/test-evidence";
const clean = c => c?.resources_released === true && c.configuration_unchanged === true &&
    c.count_unchanged === true && c.primary_unchanged === true &&
    Number.isInteger(c.before_count) && c.before_count > 0 && c.before_count === c.after_count;

export function canContinue(stage, item, plan) {
    if (item?.stage !== stage || item.entered !== true || !["passed","failed","blocked"].includes(item.status) ||
        !item.reason || item.reason === "incomplete" || !clean(item.cleanup)) return false;
    if (stage !== "media") return true;
    const expected = plan.mediaReference?.available ? [plan.mediaReference.app,item.app_sha256] : [item.app_sha256];
    const sessions = item.media_sessions;
    return Array.isArray(sessions) && sessions.length === expected.length &&
        sessions.every((s,i) => s?.app_sha256 === expected[i] && s.entered === true && clean(s.cleanup) &&
            (s.status === "passed" || (i === expected.length-1 && s.status === item.status && s.reason === item.reason)));
}

function cleanupReport(c) {
    if (!c) return null;
    return {resources_released:c.resources_released===true,configuration_unchanged:c.configuration_unchanged===true,
        count_unchanged:c.count_unchanged===true,primary_unchanged:c.primary_unchanged===true,
        before_count:c.before_count,after_count:c.after_count};
}

// Match the test-only serials and readbacks from verify_display_host.sh and DisplayHostAcceptance.
const serials = [4_000_932,4_000_933];
const positiveID = value => Number.isInteger(value) && value > 0;
const panel = (display,serial) => display?.serial === serial && display.vendor === 0x3456 &&
    display.product === 0x1234 && display.isMain === false;
function modeMatches(mode,width,height,rate,hiDPI) {
    const scale = hiDPI ? 2 : 1;
    return mode?.width === width && mode.height === height && mode.pixelWidth === width*scale &&
        mode.pixelHeight === height*scale && Number.isFinite(mode.refreshRate) && Math.round(mode.refreshRate) === Math.round(rate);
}
const displays = list => Array.isArray(list) && list.every(d=>positiveID(d?.id)) &&
    new Set(list.map(d=>d.id)).size === list.length;

function nativeReadbacks(host,driver) {
    const expected = [[false,60,"eof"],[true,60,"eof"],[false,60,"eof"],[false,59.94,"eof"],
        [false,120,"terminate"],[false,60,"parent_exit"]];
    if (host?.processes_exited !== true || host.failure !== null || host.cleanup_errors?.length !== 0 ||
        !Array.isArray(host.scenarios) || host.scenarios.length !== expected.length ||
        new Set(host.scenarios.map(row=>row?.host_pid)).size !== expected.length ||
        !expected.every(([hiDPI,hz,shutdown],i) => {
            const row = host.scenarios[i];
            return row?.shutdown === shutdown && positiveID(row.host_pid) && panel(row.actual,serials[0]) && positiveID(row.actual.displayID) &&
                modeMatches(row.actual,1920,1080,hz,hiDPI) && (shutdown === "parent_exit" ? row.host_exited === true :
                (row.hidpi === hiDPI && row.hz === hz && (shutdown === "eof" ? row.child_exit === 0 : Number.isInteger(row.child_exit))));
        })) return false;
    const baseline = driver?.baseline;
    if (driver?.status !== "passed" || !displays(baseline) || baseline.length !== host.cleanup.before_count ||
        !equal(driver.final,baseline) || baseline.some(d=>serials.includes(d.serial)) ||
        !Array.isArray(driver.scenarios) || driver.scenarios.length !== 8) return false;
    const flags = [false,true];
    let updated;
    for (const hiDPI of flags) for (const closingFirst of flags) for (const unexpectedExit of flags) {
        const row = driver.scenarios.find(s=>s?.hiDPI === hiDPI && s.closingFirst === closingFirst && s.unexpectedExit === unexpectedExit);
        if (!displays(row?.before) || row.before.length !== baseline.length+2 ||
            !equal(row.before.filter(d=>!serials.includes(d.serial)),baseline) ||
            !equal(row.after,row.before.filter(d=>d.serial !== serials[closingFirst ? 0 : 1]))) return false;
        for (const serial of serials) {
            const target = row.before.find(d=>panel(d,serial));
            if (!modeMatches(target?.mode,1920,1080,60,hiDPI)) return false;
        }
        if (hiDPI && closingFirst && !unexpectedExit) updated = row;
    }
    const observers = new Set();
    function capability(item,peers,width,height,rate,hiDPI,color) {
        const descriptor = item?.descriptor, reading = item?.reading, requested = descriptor?.modes?.[0];
        if (!positiveID(item?.hostPID) || !positiveID(reading?.observerPID) || observers.has(reading.observerPID) ||
            !displays(reading.displays) || !equal(reading.displays.filter(d=>d.id !== item.id),peers)) return false;
        observers.add(reading.observerPID);
        const target = reading.displays.find(d=>d.id === item.id);
        return panel(target,serials[0]) && descriptor?.serialNumber === target.serial && descriptor.colorMode === color &&
            requested?.width === width && requested.height === height && requested.refreshRate === rate &&
            requested.isHiDPI === hiDPI && modeMatches(target.mode,width,height,rate,hiDPI) &&
            reading.wideGamut === (color !== "sRGB") && Number.isFinite(reading.potential) && Number.isFinite(reading.reference) &&
            (reading.potential > 1) === (color === "hdr" || color === "referenceHDR") &&
            (reading.reference > 1) === (color === "referenceHDR");
    }
    const updates = [[1920,1080,60,false],[1920,1080,60,true],[800,1000,30,true],[1920,1080,60,true]];
    const colors = ["sRGB","displayP3","hdr","referenceHDR"];
    return Array.isArray(driver.updates) && driver.updates.length === updates.length && updates.every((mode,i) => {
        const item = driver.updates[i];
        return capability(item,updated.after,...mode,"sRGB") && item.hostPID === driver.updates[0].hostPID &&
            item.id === driver.updates[0].id;
    }) && equal(driver.updates.at(-1).reading.displays,updated.before) &&
        Array.isArray(driver.colors) && driver.colors.length === colors.length && colors.every(color => {
            const item = driver.colors.find(c=>c?.descriptor?.colorMode === color);
            return item?.descriptor.automaticHiDPI === true && capability(item,baseline,1200,800,60,color !== "sRGB",color);
        });
}

function receiver(item) {
    return typeof item.receiver === "string" && /^(Safari|Chrome)\/\d+(\.\d+){0,3}$/.test(item.receiver) ? item.receiver : undefined;
}

function observed(stage, item, plan) {
    if (stage === "sharing" || stage === "media") {
        const chrome = item.observations.includes("safari_main_level6_unavailable");
        if (item.observations.includes("chrome_canvas_verified") !== chrome ||
            !receiver(item)?.startsWith(chrome ? "Chrome/" : "Safari/")) return false;
    }
    if (stage === "sharing") {
        return ["local_preview","preview_updates","viewer_updates","viewer_after_preview_close","reopened_preview",
            "preview_after_disconnect","second_viewer","active_before_revoke","other_viewer_updates"].every(key => {
            const pair = item.frames?.[key];
            return Array.isArray(pair) && pair.length === 2 && pair.every(Number.isInteger) && pair[1] > pair[0];
        });
    }
    if (stage !== "media") return true;
    if (!Array.isArray(item.rounds) || item.rounds.length !== 2 || !canContinue(stage,item,plan) ||
        !item.comparison?.candidate || !item.comparison.baseline) return false;
    const [baseline,candidate] = item.rounds;
    return plan.mediaReference?.available === true && baseline?.source_fingerprint === plan.mediaReference.source &&
        baseline.app_sha256 === plan.mediaReference.app && baseline.source_fingerprint !== plan.fingerprint &&
        baseline.app_sha256 !== item.app_sha256 &&
        candidate?.source_fingerprint === plan.fingerprint && candidate.app_sha256 === item.app_sha256 &&
        item.rounds.every(row=>row.load?.browser === item.receiver && row.warmup >= 30 && row.samples?.at(-1)?.elapsed >= 90);
}
const id = value => typeof value === "string" && /^[a-zA-Z0-9_-]{1,100}$/.test(value) ? value : "unknown";

// A recorded local build can answer an incremental question only. Never use it
// to satisfy the historical release comparison, even when Git HEAD is unchanged.
export function measuredReference(plan, directory, runtime) {
    if (plan.focus !== "media") throw new Error("Measured workspaces require --stage media.");
    const path = runtime + "/signed-runtime-summary.json";
    const build = json(path), prior = json(directory + "/plan.json"), sample = json(directory + "/media.json");
    if (!build || !prior || !sample || build.status !== "passed" ||
        build.bundle_identifier !== "com.developerchen.voiddisplay.acceptance" ||
        build.destination !== plan.destination || build.revision !== prior.target ||
        ![build.source_fingerprint,build.app_sha256,build.host_sha256].every(v=>/^[a-f0-9]{64}$/.test(v)) ||
        build.source_fingerprint === plan.fingerprint || prior.fingerprint !== build.source_fingerprint ||
        sample.stage !== "media" || !sample.entered || !clean(sample.cleanup) ||
        sample.source_fingerprint !== prior.fingerprint || sample.app_sha256 !== build.app_sha256 ||
        sample.reason !== "missing_media_baseline" || !sample.observations?.includes("initial_media_measurement") ||
        sample.rounds?.length !== 1 || sample.rounds[0].app_sha256 !== build.app_sha256 ||
        sample.rounds[0].source_fingerprint !== prior.fingerprint || !(sample.rounds[0].warmup >= 30) ||
        !(sample.rounds[0].samples?.at(-1)?.elapsed >= 90)) throw new Error("No matching measured signed workspace.");
    return {available:true,kind:"measured_workspace",revision:prior.target,source:prior.fingerprint,
        app:build.app_sha256,summary:sha(readFileSync(path))};
}

function mediaReference(target, revision) {
    if (!revision) return {available:false,reason:"missing_media_baseline"};
    revision = tool("git","rev-parse","--verify","--end-of-options",revision+"^{commit}");
    if (revision === target) throw new Error("Media reference must precede the candidate.");
    tool("git","merge-base","--is-ancestor",revision,target);
    const path = process.env.AI_TMP_DIR+"/signed-runtime/baselines/"+revision+"/signed-runtime-summary.json";
    const build = json(path);
    if (build?.revision !== revision || build.clean_source !== true || build.status !== "passed" ||
        build.bundle_identifier !== "com.developerchen.voiddisplay.acceptance" ||
        ![build.source_fingerprint,build.host_sha256,build.app_sha256].every(v=>/^[a-f0-9]{64}$/.test(v))) {
        return {available:false,revision,reason:"missing_media_baseline"};
    }
    return {available:true,revision,source:build.source_fingerprint,app:build.app_sha256,summary:sha(readFileSync(path))};
}

export function planFor({target, focus, mediaReference, fingerprint, unitInput, checksInput, xcodeInput, range, paths, destination, methods, tools}) {
    if (focus && ![...Object.keys(desktop),"native","desktop"].includes(focus)) throw new Error("Invalid supplemental stage");
    const isolatedStage = focus && focus !== "desktop";
    const risks = !isolatedStage ? scope(range.base ? paths : null) : focus === "native" ? {display:"requested"} :
        focus === "media" ? {media:"requested"} : {};
    const stages = Object.keys(desktop).filter(s => isolatedStage ? s === focus : s !== "media" || risks.media);
    const scenarios = [
        ...Object.entries(behavior).map(([name,cases]) => ({name,environment:"isolated",reason:risks[name] ?? "every_candidate",
            entry:"scripts/ci/unit.sh",cases})),
        {name:"integration",environment:"isolated",reason:"every_candidate",entry:"scripts/ci/unit.sh",cases:integration},
        {name:"ui",environment:"isolated_ui",reason:"every_candidate",entry:"scripts/ci/ui_smoke.sh",cases:methods},
        ...stages.map(name => ({name,environment:"signed",reason:risks[name] ?? "every_candidate",entry:"DesktopAcceptance",
            observations:desktop[name]}))
    ];
    if (risks.media) scenarios.push({name:"hardware",environment:"local",reason:risks.media,entry:"scripts/ci/unit.sh",cases:hardware});
    if (risks.display) scenarios.push({name:"native",environment:"signed",reason:risks.display,
        entry:"scripts/dev/verify_display_host.sh",observations:["lifecycle","update","color","cleanup"]});
    if (risks.release) scenarios.push({name:"release",environment:"offline",reason:risks.release,
        entry:"scripts/ci/test_release_evidence.sh",observations:["publish","recovery","missing_architecture","asset_preflight"]});
    return {version:1,run:randomUUID(),target,fingerprint,unitInput,unitKey:unitCaseKey(unitInput,tools),xcodeInput,range,mediaReference,paths,risks,tools,destination,
        focus:focus || undefined,ui:focus ? undefined : full,stages,
        scenarios:focus ? [{name:"safety",environment:"isolated",entry:"scripts/ci/unit.sh",cases:desktopSafety},
            ...scenarios.filter(s=>(!isolatedStage || s.name===focus) && s.environment==="signed")] : scenarios,
        signature:sha(JSON.stringify([checksInput,destination,tools]))};
}

function safetyConflict(plan) {
    return unitConflict(evidenceRoot, {case_key:plan.unitKey}, desktopSafety.map(id=>({id})));
}

// Reuse a passing full or targeted run only while its exact result file exists.
function readSafety(plan) {
    const key = plan.unitKey;
    const receipt = json(evidenceRoot+"/unit/desktop/"+key+".json");
    if (!receipt?.run || !receipt.scope_key || receipt.case_key !== key || receipt.fingerprint !== plan.unitInput) return null;
    let bytes, result;
    try {
        bytes = readFileSync(receipt.results);
        result = JSON.parse(bytes);
    } catch { return null; }
    const cases = safetyCases(result?.cases);
    if (!cases || sha(bytes) !== receipt.digest || result.run !== receipt.run || result.fingerprint !== plan.unitInput ||
        result.errors?.length !== 0) return null;
    return {...receipt,cases};
}

export function automationErrors(plan,e) {
    const errors = [];
    const fail = (stage,reason) => errors.push({stage,reason});
    if (e.conflict) errors.push({stage:"unit",reason:"unresolved_prior_failure",detail:e.conflict});
    if (e.uiConflict) errors.push({stage:"ui",reason:"unresolved_prior_failure",detail:e.uiConflict});
    const {regression:r,unit:u,summary,ui,uiReport,release:rel} = e;
    if (r?.status !== "passed" || r.source_fingerprint !== plan.fingerprint || r.destination !== plan.destination ||
        !r.ui_tests_enabled || !r.xcode_preflight_enabled || !r.release_smoke_enabled ||
        r.ui_selector !== full) fail("regression", id(r?.phase ?? "missing_or_reduced"));
    if (u?.mode !== "full" || u.coverage !== "YES" || !u.run || u.fingerprint !== plan.unitInput || u.errors?.length !== 0 ||
        u.filters?.length !== 0 || !(u.packages >= 2) || !Array.isArray(u.cases) ||
        summary?.status !== "passed" || summary.mode !== "full" || summary.run !== u.run ||
        summary.case_key !== plan.unitKey || !summary.scope_key ||
        r?.unit?.run !== u.run || !/^[a-f0-9]{64}$/.test(summary.coverage_sha256) ||
        r.unit.coverage_sha256 !== summary.coverage_sha256 || summary.fingerprint !== plan.unitInput ||
        !summary.javascript_tests_enabled || !summary.go_tests_enabled || summary.go_race !== true || summary.go_package_count !== u.packages ||
        summary.javascript_test_count !== u.cases.filter(c=>c.id.startsWith("tap/")).length ||
        summary.swift_test_count !== u.cases.filter(c=>! /^(go|tap)\//.test(c.id)).length) fail("unit","incomplete");
    const required = [...core,...integration,...(plan.risks.media ? hardware : [])];
    const cases = (u?.cases ?? []).filter(c => !u.optional?.includes(c.id) || required.includes(c.id) ||
        c.status !== "skipped" || !c.id.startsWith("DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/"));
    // Only Swift discovery extends the independent integration inventory.
    const swift = (u?.required ?? []).filter(id=>! /^(go|tap)\//.test(id));
    const expected = new Set([...required,...swift]);
    for (const error of reconcile(expected,cases)) {
        fail("unit",expected.has(error.id) ? error.id+" "+id(error.reason) : id(error.reason));
    }
    const methods = plan.scenarios.find(c => c.name === "ui").cases;
    if (ui?.status !== "passed" || ui.build_only !== false || !ui.build_key || ui.source_fingerprint !== plan.xcodeInput ||
        ui.only_testing?.length !== 1 || ui.only_testing[0] !== full || !ui.result_bundle ||
        !validUIResults(uiReport?.cases ?? [],methods)) fail("ui",id(ui?.reason ?? "missing_cases"));
    if (rel?.status !== "passed" || rel.arch !== "arm64" || rel.label !== "arm64") fail("release_build","missing_arm64");
    return errors;
}

export function judge(plan,e,prior=[]) {
    const errors = plan.focus ? [] : automationErrors(plan,e);
    const checks = (e.checks ?? []).map(c => ({name:id(c.name),status:id(c.status),reason:id(c.reason),seconds:c.seconds}));
    const check = name => checks.find(c => c.name === name);
    const failedUI = e.uiReport?.first_failure;
    if (check("regression")?.status === "failed" && e.regression?.phase === "ui" &&
        plan.scenarios.find(s=>s.name==="ui").cases.includes(failedUI)) check("regression").selector=failedUI;
    const required = ["signed","desktop_build",...plan.stages];
    if (plan.focus) {
        required.push("safety");
        if (!e.safety?.run || e.safety.case_key !== plan.unitKey || e.safety.fingerprint !== plan.unitInput ||
            !safetyCases(e.safety.cases)) {
            errors.push({stage:"safety",reason:"missing_protection_evidence"});
        }
        if (e.conflict) errors.push({stage:"safety",reason:"unresolved_prior_failure",detail:e.conflict});
    }
    if (!plan.focus) required.push("format","regression","coverage");
    if (plan.risks.media) {
        if (!plan.focus) required.push("encoder");
        if (check("media")?.status === "passed") required.push("media_readback");
    }
    if (plan.risks.display) required.push("native");
    if (!plan.focus && plan.risks.release) required.push("release");
    for (const name of required) {
        const rows = checks.filter(c => c.name === name);
        if (rows.length !== 1 || rows[0].status !== "passed") errors.push({stage:name,reason:rows.length>1 ? "duplicate" : id(rows[0]?.reason ?? "not_run")});
    }
    if (!plan.focus && (e.coverage?.source_fingerprint !== plan.fingerprint || !Object.keys(e.coverage.modules ?? {}).length || e.coverageSummary?.status !== "passed" ||
        [e.coverageSummary,e.coverage].some(record => record.unit?.run !== e.unit?.run ||
            record.unit?.coverage_sha256 !== e.summary?.coverage_sha256))) errors.push({stage:"coverage",reason:"missing_report"});
    if (!plan.focus && plan.risks.media && (e.encoder?.status !== "passed" || e.encoder.source_fingerprint !== plan.fingerprint)) {
        errors.push({stage:"encoder",reason:"incomplete"});
    }
    const signed = e.signed;
    if (signed?.status !== "passed" || signed.bundle_identifier !== "com.developerchen.voiddisplay.acceptance" ||
        signed.source_fingerprint !== plan.fingerprint || signed.destination !== plan.destination ||
        !signed.signing_authority?.startsWith("Apple Development: ") || !signed.team_identifier ||
        ![signed.app_sha256,signed.host_sha256].every(v => /^[a-f0-9]{64}$/.test(v))) errors.push({stage:"signed",reason:"identity_unverified"});
    const sessions = [];
    for (const stage of plan.stages) {
        const item = e.sessions?.[stage];
        if (!item) {
            if (check(stage)?.status === "passed") errors.push({stage,reason:"missing_desktop_record"});
            continue;
        }
        const missing = desktop[stage].filter(observation => !item.observations?.includes(observation));
        const valid = item.entered === true && item.stage === stage && item.status === "passed" && item.source_fingerprint === plan.fingerprint &&
            item.app_sha256 === signed?.app_sha256 && !missing.length && clean(item.cleanup) &&
            observed(stage,item,plan);
        if (!valid && (item.status === "passed" || !errors.some(row => row.stage === stage && row.reason === item.reason))) {
            errors.push({stage,reason:item.status === "passed" ? "invalid_observations" : id(item.reason)});
        }
        if (item.entered && !clean(item.cleanup)) errors.push({stage,reason:"desktop_cleanup_failed"});
        const c = item.reason === "incomplete" ? null : item.cleanup;
        sessions.push({stage,status:id(item.status),reason:id(item.reason),missing,
            receiver:receiver(item),
            observations:[...desktop[stage],"initial_media_measurement","safari_main_level6_unavailable","chrome_canvas_verified"]
                .filter(o => item.observations?.includes(o)),
            cleanup:cleanupReport(c)});
    }
    if (plan.risks.display && check("native")?.status !== "blocked") {
        const cleanup = cleanupReport(e.native?.cleanup);
        const valid = clean(cleanup) && nativeReadbacks(e.native,e.driver);
        if (!valid) errors.push({stage:"native",reason:cleanup && !clean(cleanup) ? "desktop_cleanup_failed" : "missing_native_readback"});
        if (e.native) sessions.push({stage:"native",status:valid ? id(check("native")?.status) : "failed",cleanup});
    }
    for (const item of checks) if (item.status !== "passed" && !required.includes(item.name)) errors.push({stage:id(item.name),reason:id(item.reason)});
    for (const record of prior) {
        if (record.signature !== plan.signature) continue;
        for (const attempt of record.failures) {
            const baseline = attempt.name === "baseline_output" && plan.risks.media;
            if (plan.focus && !required.includes(attempt.name) && !baseline) continue;
            if (baseline && attempt.reason === "media_reference_changed" && record.referenceSummary &&
                plan.mediaReference?.available && plan.mediaReference.summary &&
                plan.mediaReference.summary !== record.referenceSummary &&
                check("baseline_output")?.status === "passed") continue;
            if (["media","media_readback"].includes(attempt.name) && record.reference &&
                ["media_sources_or_load_not_comparable","media_receiver_resolution_changed","identical_media_baseline"].includes(attempt.reason) &&
                record.reference !== referenceKey(plan)) continue;
            if (!attemptVerdict([attempt,check(attempt.name)]).passed) errors.push({stage:attempt.name,reason:"unresolved_"+attempt.reason});
        }
    }
    return {run:plan.run,target:plan.target,source_fingerprint:plan.fingerprint,media_reference:plan.mediaReference,local:plan.focus || errors.length ? "incomplete" : "passed",
        supplemental:plan.focus ? {stage:plan.focus,status:errors.length ? "incomplete" : "passed"} : undefined,
        first_failure:prior.find(p=>p.signature===plan.signature && p.focus===plan.focus && p.first)?.first ?? prior.find(p=>p.signature===plan.signature && p.failures.length)?.failures[0] ?? checks.find(c=>c.status!=="passed") ?? errors[0],
        errors,sessions,checks,optional_skips:e.unit?.optional ?? [],reused:e.regression?.resumed_stages ?? [],
        ui_execution:{build_reused:e.ui?.build_reused,results_reused:e.ui?.test_evidence_reused || e.regression?.resumed_stages?.includes("ui") || false,
            bundle:e.ui?.result_bundle,launches:e.regression?.resumed_stages?.includes("ui") ? 0 : e.uiReport?.executed_launches},
        go_race:e.summary?.go_race === true,
        counts:{swift:e.summary?.swift_test_count,javascript:e.summary?.javascript_test_count,go:e.summary?.go_package_count,
            ui:e.uiReport?.unique_tests},
        remote:e.remote ?? {main_ci:"not_checked",release_workflow:"not_checked",tag:"not_checked",downloads:"not_checked"},
        untested:["physical_panel","hardware_hotplug","cross_device_playback","installation",
            ...(sessions.some(s=>s.observations?.includes("safari_main_level6_unavailable")) ? ["safari_playback"] : [])]};
}

// A different invocation may have left successful output for a phase we never reached.
export function readRegression(root, ledger = evidenceRoot) {
    const regression = json(root+"/full-regression-summary.json");
    if (regression?.status === "failed") regression.unit = json(root+"/unit-receipt.json");
    const list = root+"/completed";
    const stages = new Set(existsSync(list) ? readFileSync(list,"utf8").split("\n") : []);
    const unit = stages.has("unit") ? json(root+"/unit/test-results.json") : null;
    const summary = stages.has("unit") ? json(root+"/unit/unit-summary.json") : null;
    const ranUI = stages.has("ui") || regression?.phase === "ui";
    const ui = ranUI ? json(root+"/xcode-test/ui-smoke-summary.json") : null;
    return {regression,unit,summary,ui,
        conflict:summary?.case_key && Array.isArray(unit?.cases) ? unitConflict(ledger,summary,unit.cases) : null,
        uiConflict:ui?.build_key ? uiConflict(ledger+"/ui/failures/"+ui.build_key,[full]) : null,
        uiReport:ranUI ? json(root+"/xcode-test/ui-test-report.json") : null,
        release:stages.has("release-smoke-arm64") ? json(root+"/release-smoke-arm64/release-smoke-summary.json") : null};
}

// The app may be running before a viewer or capture attempt has started.
export function failedAttempt(check, session) {
    if (check.status !== "blocked") return ["failed","unknown","interrupted"].includes(check.status);
    if (!session?.entered) return false;
    const observations = session.observations ?? [];
    if (!clean(session.cleanup) || observations.includes("abnormal_exit")) return true;
    if (check.name === "media" && check.reason === "missing_media_baseline" &&
        observations.includes("initial_media_measurement")) return false;
    if (["sharing","media"].includes(check.name) && !observations.includes("viewer_updates") &&
        ["lan_address_unavailable","safari_direct_route_unverified"].includes(check.reason)) return false;
    if (
        !["sharing","media"].includes(check.name) || observations.includes("safari_canvas_verified")) return true;
    // The full success contract requires actual capture permission, canvas and fresh frames.
    // The first setup blocker stays in the history even after those have all been observed.
    return !(check.reason === "safari_remote_automation_disabled" && observations.includes("automation_blocked_before_viewing") ||
        check.reason === "screen_capture_denied" && observations.includes("capture_blocked_before_test"));
}

export function referenceKey({mediaReference: ref}) {
    return ref?.available ? sha(JSON.stringify([ref.revision,ref.source,ref.app])) : undefined;
}

function report(out,root,plan) {
    const lines = file => existsSync(file) ? readFileSync(file,"utf8").trim().split("\n").filter(Boolean).map(line=>JSON.parse(line)) : [];
    const checks = lines(out+"/checks.jsonl");
    const ledger = evidenceRoot+"/candidate";
    mkdirSync(ledger,{recursive:true});
    const history = ledger+"/"+plan.signature+".jsonl";
    const prior = lines(history);
    const ranRegression = checks.some(c=>c.name==="regression" && ["passed","failed"].includes(c.status) ||
        c.name==="regression" && c.reason==="ui_setup");
    const e = {...readRegression(ranRegression ? root+"/regression" : out+"/not-run"),checks,
        signed:json(out+"/signed.json"),native:json(out+"/native/native-acceptance.json"),driver:json(out+"/native/native-driver-acceptance.json"),
        sessions:Object.fromEntries(plan.stages.map(s => [s,json(out+"/"+s+".json")])),
        coverageSummary:json(out+"/coverage/coverage-summary.json"),coverage:json(out+"/coverage/coverage-report.json"),encoder:json(out+"/encoder/validation.json")};
    if (plan.focus) {
        e.safety = json(out+"/safety.json");
        e.conflict = safetyConflict(plan);
    }
    const result = judge(plan,e,prior);
    const failures = result.checks.filter(c => failedAttempt(c,e.sessions[c.name]));
    for (const row of result.errors) {
        if (row.reason.startsWith("unresolved_")) continue;
        if (row.reason === "desktop_cleanup_failed" || result.checks.some(c=>c.name === row.stage && c.status === "passed")) {
            failures.push({name:row.stage,status:"failed",reason:row.reason});
        }
    }
    const attempt = {run:plan.run,focus:plan.focus,signature:plan.signature,reference:referenceKey(plan),referenceSummary:plan.mediaReference?.summary,first:result.first_failure,failures};
    appendFileSync(history,JSON.stringify(attempt)+"\n");
    save(out+"/results.json",{...result,attempt:prior.filter(a=>a.signature===plan.signature).length+1,
        unit_run:e.unit?.run ?? e.safety?.run,required:plan.focus ? desktopSafety : e.unit?.required,actual:e.unit?.cases ?? e.safety?.cases,
        ui:e.uiReport?.cases?.map(({selector,result,entered,attempt})=>({selector,result,entered,attempt})),
        signed:e.signed && {app_sha256:e.signed.app_sha256,host_sha256:e.signed.host_sha256}});
    save(out+"/report.json",result);
    const md = [plan.focus ? "# VoidDisplay 定向补验 · "+plan.focus+" · "+result.supplemental.status : "# VoidDisplay 本机候选验收","","- 本机 "+result.local,"- 提交 "+plan.target,
        "- 比较起点 "+(plan.range.tag ?? plan.range.reason),"- 远端主分支 CI、Release、标签与双架构下载均未核对",
        ...(plan.mediaReference?.kind==="measured_workspace" ? ["- 仅比较先前实测工作区 "+plan.mediaReference.source+"，不代表相对公开版本的性能变化。"] : []),
        "- 实体面板、真实插拔、跨设备观看与安装未实测",
        ...(result.untested.includes("safari_playback") ? ["- Safari 未声明 H.265 Main Level 6，未验证其视频播放"] : []),
        ...result.sessions.filter(s=>s.receiver).map(s=>"- "+s.stage+" 接收端 "+s.receiver),
        "","| 阶段 | 结果 | 原因 | 耗时（秒） |","|---|---|---|---:|",
        ...checks.map(c=>`| ${c.name} | ${c.status} | ${c.reason} | ${c.seconds} |`),
        "","## 缺失或失败",...result.errors.map(x=>"- "+x.stage+" · "+x.reason),
        "","## 清理与复查",...result.sessions.map(s=>"- "+s.stage+" "+JSON.stringify(s.cleanup ?? null)),
        "","修复后只运行受影响的用例。同一输入的首次失败会保留。准备发版时才执行完整候选验收。"];
    writeFileSync(out+"/report.md",md.join("\n")+"\n");
    const outcome = result.supplemental ? plan.focus+" supplement "+result.supplemental.status : "candidate "+result.local;
    console.log("Local "+outcome+" · "+out+"/report.md");
    if ((result.supplemental?.status ?? result.local) !== "passed") process.exitCode=1;
}

if (existsSync(process.argv[1]??"") && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
    const [action,out,root,destination,base,reference,focus] = process.argv.slice(2);
    if (action === "plan") {
        const target = tool("git","rev-parse","HEAD");
        const range = focus && focus !== "desktop" && (focus !== "media" || reference) ? {reason:"supplemental"} : releaseBase(target,base);
        let paths = null;
        try { paths = JSON.parse(tool(process.env.TOOL_ROOT+"/scripts/ci/classify.sh","--paths-only","--base",range.base??target,"--head",target)); }
        catch { range.reason = "git_read_failed"; }
        const [fingerprint, unitInput, checksInput, xcodeInput] = tool(process.execPath,
            process.env.TOOL_ROOT+"/scripts/lib/source_fingerprint.mjs",process.cwd(),"all","unit","checks","xcode").split(" ");
        const browserVersion = name => version("/usr/bin/plutil","-extract","CFBundleShortVersionString","raw",
            "/Applications/"+name+".app/Contents/Info.plist");
        const tools = {safari:browserVersion("Safari"),chrome:browserVersion("Google Chrome"),xcode:version("xcodebuild","-version"),swift:version("swift","--version"),node:process.version,
            go:version("go","version"),os:version("sw_vers","-buildVersion"),arch:tool("uname","-m")};
        const plan = planFor({target,focus,fingerprint,unitInput,checksInput,xcodeInput,range,paths,destination,methods:uiMethods(process.cwd()),tools});
        if (plan.risks.media) {
            plan.mediaReference = reference?.startsWith("measured:") ?
                measuredReference(plan, reference.slice("measured:".length), process.env.AI_TMP_DIR + "/signed-runtime/current") :
                mediaReference(target, reference || (range.base !== target ? range.base : null));
            console.log("Media reference · "+(plan.mediaReference.reason ?? plan.mediaReference.revision));
        }
        save(out+"/plan.json",plan);
        console.log("Candidate plan · "+out+"/plan.json");
    } else {
        const plan = json(out+"/plan.json");
        if (action === "can-continue") {
            const stage = root;
            if (!canContinue(stage,json(out+"/"+stage+".json"),plan)) process.exitCode = 1;
        } else if (action === "safety" || action === "can-enter") {
            // Only missing evidence may be filled. Recheck after the signed build.
            const conflict = safetyConflict(plan);
            if (conflict) {
                console.error("Unresolved safety failure:",conflict);
                process.exitCode = 1;
            } else if (action === "safety") {
                const proof = readSafety(plan);
                if (!proof) process.exitCode = 2;
                else save(out+"/safety.json",proof);
            }
        } else if (action === "automation") {
            const evidence = readRegression(root+"/regression");
            const errors=automationErrors(plan,evidence);
            if (errors.length) {
                console.error(errors.slice(0,10));
                // Static and isolation tests passed if the runner reached the UI or postflight phase.
                const phase = json(root+"/regression/full-regression-summary.json")?.phase;
                process.exitCode = ["ui","postflight"].includes(phase) &&
                    errors.every(c => c.stage !== "unit") ? 2 : 1;
            }
        } else if (action === "report") report(out,root,plan);
        else throw new Error("Invalid action");
    }
}
