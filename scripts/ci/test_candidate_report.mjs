import {strict as assert} from "node:assert";
import {readFileSync,writeFileSync,mkdirSync,mkdtempSync,rmSync} from "node:fs";
import {test} from "node:test";
import {safetyCases} from "../lib/test_results.mjs";
import {uiTestReport, combineUITestReports} from "../lib/ui_test_report.mjs";
import {canContinue, failedAttempt, judge, planFor, referenceKey, measuredReference, readRegression} from "../lib/candidate_report.mjs";
import {core, integration, hardware, desktop, desktopSafety, stability, removalCommand} from "../lib/verification.mjs";

const fingerprint = "candidate-input";
const destination = "platform=macOS,arch=arm64";
const selector = "VoidDisplayUITests/Menu/testOpen";
const input = {target:"head",fingerprint,unitInput:fingerprint,checksInput:fingerprint,xcodeInput:"xcode",range:{base:"previous"},paths:["README.md"],
    destination,methods:[selector],tools:{swift:"6.4"}};
const plan = planFor(input);
const passed = id => ({id,status:"passed"});
const rows = ids => ids.map(passed);
const app = "a".repeat(64);

function fixture() {
    const status = "passed", source_fingerprint = fingerprint;
    const cleanup = {resources_released:true,configuration_unchanged:true,count_unchanged:true,
        primary_unchanged:true,before_count:2,after_count:2};
    const checks = ["format","regression","coverage","signed","desktop_build",...plan.stages].map(name=>({name,status,reason:"passed"}));
    const sessions = Object.fromEntries(plan.stages.map(stage=>[stage,{
        stage,status,observations:desktop[stage],receiver:stage==="sharing"?"Safari/27.2":undefined,entered:true,source_fingerprint,app_sha256:app,cleanup,
        frames:Object.fromEntries(desktop[stage].map(key=>[key,[100,102]]))
    }]));
    const required = [...core,...integration];
    return {
        checks,sessions,regression:{unit:{run:"all",coverage_sha256:app},status,destination,source_fingerprint,
            ui_selector:plan.ui,ui_tests_enabled:true,xcode_preflight_enabled:true,release_smoke_enabled:true},
        summary:{status,case_key:plan.unitKey,scope_key:"scope",coverage_sha256:app,run:"all",fingerprint,mode:"full",swift_test_count:core.length,javascript_test_count:integration.filter(c=>c.startsWith("tap/")).length,
            go_package_count:2,javascript_tests_enabled:true,go_tests_enabled:true,go_race:true},
        unit:{mode:"full",coverage:"YES",filters:[],fingerprint,run:"all",errors:[],packages:2,cases:rows(required),required},
        ui:{status,build_only:false,build_key:"ui-key",source_fingerprint:"xcode",only_testing:[plan.ui],result_bundle:"results"},
        uiReport:{unique_tests:1,cases:[{selector,result:"Passed"}]},
        release:{status,arch:"arm64",label:"arm64"},
        coverageSummary:{status,unit:{run:"all",coverage_sha256:app}},coverage:{source_fingerprint,unit:{run:"all",coverage_sha256:app},modules:{Runtime:{}}},
        signed:{status,destination,source_fingerprint,team_identifier:"team",bundle_identifier:"com.developerchen.voiddisplay.acceptance",
            signing_authority:"Apple Development: verified",app_sha256:app,host_sha256:"b".repeat(64)}
    };
}

test("an unknown base expands scope, remote evidence stays independent",()=>{
    const expanded = planFor({...input,range:{base:null}});
    assert.deepEqual(Object.keys(expanded.risks),["display","media","release"]);
    const e = fixture();
    assert.equal(judge(expanded,e).local,"incomplete");
    assert.deepEqual(judge(plan,e).errors,[]);
    assert.equal(judge(plan,{...e,remote:{passed:false}}).local,"passed");
    assert.ok(readFileSync("docs/testing/testing-strategy.md","utf8").includes(removalCommand));
});

test("the full unit run supplies each required stability case once with Go race detection",()=>{
    const unitCases = plan.scenarios.filter(s=>s.entry==="scripts/ci/unit.sh").flatMap(s=>s.cases);
    assert.equal(judge(plan,fixture()).go_race,true);
    for (const id of stability) {
        assert.equal(unitCases.filter(c=>c===id).length,1);
        const e = fixture();
        e.unit.cases = e.unit.cases.filter(c=>c.id!==id);
        e.unit.required = e.unit.required.filter(c=>c!==id);
        e.summary.swift_test_count--;
        assert.ok(judge(plan,e).errors.some(row=>row.stage==="unit" && row.reason===id+" missing"));
    }
});

test("final reporting sees a concurrent failure after regression without rerunning tests",t=>{
    const root = process.env.AI_TMP_DIR ?? ".ai-tmp";
    mkdirSync(root,{recursive:true});
    const dir = mkdtempSync(root+"/final-unit.");
    t.after(()=>rmSync(dir,{recursive:true,force:true}));
    const e = fixture();
    const failures = dir+"/unit/failures/"+plan.unitKey;
    mkdirSync(failures,{recursive:true});
    writeFileSync(dir+"/completed","unit\n");
    writeFileSync(dir+"/unit/unit-summary.json",JSON.stringify(e.summary));
    writeFileSync(dir+"/unit/test-results.json",JSON.stringify(e.unit));
    const report = () => judge(plan,{...e,conflict:readRegression(dir,dir).conflict});
    assert.equal(report().local,"passed");
    const publish = failure => writeFileSync(failures+"/late.json",JSON.stringify(failure));
    for (const failure of [{failed:[core[0]]}, {failed:[],swift_scope:{filters:[]}},
        {failed:[],incomplete:["go"]}, {failed:[],incomplete:["tap"]}]) {
        publish(failure);
        assert.equal(report().local,"incomplete");
        assert.ok(report().errors.some(e=>e.stage==="unit" && e.reason==="unresolved_prior_failure"));
    }
    publish({failed:["OtherSuite/untested()"]});
    assert.equal(report().local,"passed");
    mkdirSync(dir+"/failures");
    writeFileSync(dir+"/failures/scope","earlier failure");
    assert.equal(report().local,"incomplete");
});

test("a late UI interruption invalidates the adopted full UI report for that build",t=>{
    const root = process.env.AI_TMP_DIR ?? ".ai-tmp";
    mkdirSync(root,{recursive:true});
    const dir = mkdtempSync(root+"/final-ui.");
    t.after(()=>rmSync(dir,{recursive:true,force:true}));
    const e = fixture();
    mkdirSync(dir+"/xcode-test");
    writeFileSync(dir+"/completed","ui\n");
    writeFileSync(dir+"/xcode-test/ui-smoke-summary.json",JSON.stringify(e.ui));
    const report = () => judge(plan,{...e,uiConflict:readRegression(dir,dir).uiConflict});
    const publish = key => {
        const failures = dir+"/ui/failures/"+key;
        mkdirSync(failures,{recursive:true});
        writeFileSync(failures+"/late.json",JSON.stringify({selectors:[selector],reason:"interrupted"}));
    };
    publish("other-build");
    assert.equal(report().local,"passed");
    publish(e.ui.build_key);
    assert.equal(report().local,"incomplete");
    assert.ok(report().errors.some(error=>error.stage==="ui" && error.reason==="unresolved_prior_failure"));
});

test("protection evidence ignores optional hardware skips but requires each safeguard once",()=>{
    const required = rows(desktopSafety);
    assert.deepEqual(safetyCases([...rows(core),{id:hardware[0],status:"skipped"}]),required);
    assert.equal(safetyCases([...required,required[0]]),null);
    assert.equal(safetyCases(required.slice(1)),null);
    assert.equal(safetyCases([{...required[0],status:"skipped"},...required.slice(1)]),null);
});

test("a verified supplemental journey never grants full acceptance",()=>{
    const p = planFor({...input,focus:"sharing",range:{base:null}});
    assert.deepEqual(p.scenarios.map(s=>s.name),["safety","sharing"]);
    assert.deepEqual(p.stages,["sharing"]);
    const e = fixture();
    e.checks = e.checks.filter(c=>["desktop_build","signed","sharing"].includes(c.name));
    e.checks.push({name:"safety",status:"passed",reason:"verified"});
    assert.equal(judge(p,e).supplemental.status,"incomplete");
    e.safety = {run:"safe",case_key:p.unitKey,fingerprint,cases:rows(desktopSafety)};
    assert.equal(judge(p,{...e,conflict:"late"}).supplemental.status,"incomplete");
    for (const change of [{fingerprint:"old"},{case_key:"old"},{cases:rows(desktopSafety.slice(1))}]) {
        assert.equal(judge(p,{...e,safety:{...e.safety,...change}}).supplemental.status,"incomplete");
    }
    const result = judge(p,e);
    assert.equal(result.local,"incomplete");
    assert.equal(result.supplemental.status,"passed");
    delete e.sessions.sharing.frames.active_before_revoke;
    assert.equal(judge(p,e).supplemental.status,"incomplete");
    assert.throws(()=>planFor({...input,focus:"unknown"}));
    const all = planFor({...input,focus:"desktop",range:{base:null}});
    assert.deepEqual(all.scenarios.map(s=>s.name),["safety","single","dual","sharing","media","native"]);
    const subset = planFor({...input,focus:"desktop"});
    const complete = fixture();
    complete.checks.push({name:"safety",status:"passed",reason:"verified"});
    const full = judge(subset, {...complete,safety:e.safety});
    assert.equal(full.local,"incomplete");
    assert.equal(full.supplemental.status,"passed");
});

test("media acceptance requires one complete baseline and candidate comparison",()=>{
    const p = planFor({...input,paths:["Sources/VoidDisplaySharing/Encoder.swift"],
        mediaReference:{available:true,source:"previous",app:"c".repeat(64)}});
    const e = fixture();
    e.unit.cases.push(...rows(hardware));
    e.summary.swift_test_count += hardware.length;
    e.checks.push(...["encoder","media","media_readback"].map(name=>({name,status:"passed",reason:"passed"})));
    e.encoder = {status:"passed",source_fingerprint:fingerprint};
    const {receiver,cleanup} = e.sessions.sharing;
    const sample = (source_fingerprint,app_sha256) => ({source_fingerprint,app_sha256,
        load:{browser:receiver},warmup:30,samples:[{elapsed:0},{elapsed:90}]});
    e.sessions.media = {...e.sessions.sharing,stage:"media",reason:"passed",observations:desktop.media,
        comparison:{baseline:{},candidate:{}},media_sessions:[p.mediaReference.app,app].map(app_sha256=>
            ({app_sha256,entered:true,status:"passed",reason:"passed",cleanup:{...cleanup}})),
        rounds:[sample("previous","c".repeat(64)),sample(fingerprint,app)]};
    assert.equal(judge(p,e).local,"passed");
    const prior = [{signature:p.signature,reference:referenceKey(p),
        failures:[{name:"media",status:"unknown",reason:"media_receiver_resolution_changed"}]}];
    assert.equal(judge(p,e,prior).local,"incomplete");
    prior[0].reference = referenceKey({mediaReference:{...p.mediaReference,source:"older"}});
    assert.equal(judge(p,e,prior).local,"passed");
    for (const reason of ["media_investigation_required","desktop_cleanup_failed","unknown"]) {
        prior[0].failures[0].reason = reason;
        assert.equal(judge(p,e,prior).local,"incomplete");
    }
    const changed = [{signature:p.signature,referenceSummary:"A",failures:[
        {name:"baseline_output",status:"failed",reason:"media_reference_changed"}]}];
    p.mediaReference.summary = "B";
    assert.equal(judge(p,e,changed).local,"incomplete");
    e.checks.push({name:"baseline_output",status:"passed",reason:"passed"});
    assert.equal(judge(p,e,changed).local,"passed");
    for (const reason of ["exit_1","invalid_signature"]) {
        changed[0].failures[0] = {name:"baseline_output",status:"interrupted",reason};
        assert.equal(judge(p,e,changed).local,"incomplete");
    }
    changed[0].failures[0] = {name:"baseline_output",status:"failed",reason:"media_reference_changed"};
    p.mediaReference.summary = "A";
    assert.equal(judge(p,e,changed).local,"incomplete");
    assert.equal(judge({...p,focus:"media"},e,changed).supplemental.status,"incomplete");
    const media = structuredClone(e.sessions.media);
    media.status = "failed";
    media.reason = "media_investigation_required";
    assert.ok(canContinue("media",media,p));
    assert.ok(failedAttempt({name:"media",status:media.status,reason:media.reason},media));
    media.media_sessions[0].observations = ["safari_canvas_verified"];
    media.observations = ["capture_blocked_before_test"];
    assert.ok(!failedAttempt({name:"media",status:"blocked",reason:"screen_capture_denied"},media));
    media.media_sessions.pop();
    assert.ok(!canContinue("media",media,p));
    assert.throws(()=>measuredReference(p, ".", "."), /stage media/);
    const bad = structuredClone(e);
    bad.unit.cases.at(-1).status = "skipped";
    bad.unit.optional = [hardware.at(-1)];
    assert.ok(judge(p,bad).errors.some(row=>row.stage==="unit"));
    assert.equal(judge({...p,mediaReference:null},e).local,"incomplete");
    assert.equal(judge(p,{...e,checks:e.checks.filter(c=>c.name!=="media_readback")}).local,"incomplete");
    for (const mutate of [
        m=>m.rounds.pop(), m=>m.rounds.push(...m.rounds), m=>m.rounds.reverse(),
        m=>m.rounds[0].source_fingerprint=fingerprint, m=>m.rounds[1].app_sha256="old",
        m=>m.rounds[0].warmup=29, m=>m.rounds[1].samples.at(-1).elapsed=89,
        m=>m.media_sessions.pop(), m=>m.media_sessions[0].cleanup.resources_released=false, m=>m.media_sessions.reverse(),
        m=>m.comparison.candidate=null
    ]) {
        const invalid = structuredClone(e);
        mutate(invalid.sessions.media);
        assert.ok(judge(p,invalid).errors.some(row=>row.stage==="media" && row.reason==="invalid_observations"),String(mutate));
    }
});

test("the actual receiver needs a matching canvas and codec decision, without exposing arbitrary fields",()=>{
    const e = fixture();
    const sharing = e.sessions.sharing;
    const safari = sharing.observations;
    sharing.receiver = "Chrome/159.0.8154.58";
    assert.equal(judge(plan,e).local,"incomplete");
    sharing.observations = [...safari,"safari_main_level6_unavailable","chrome_canvas_verified"];
    const verified = judge(plan,e);
    assert.equal(verified.local,"passed");
    assert.equal(verified.sessions.find(s=>s.stage==="sharing").receiver,sharing.receiver);
    assert.ok(verified.untested.includes("safari_playback"));
    sharing.observations = [...safari,"safari_main_level6_unavailable"];
    assert.equal(judge(plan,e).local,"incomplete");
    sharing.receiver = "Safari/27.2";
    assert.equal(judge(plan,e).local,"incomplete");
    sharing.receiver = "Chrome/159?link=private";
    const invalid = judge(plan,e);
    assert.equal(invalid.local,"incomplete");
    assert.ok(!JSON.stringify(invalid).includes("private"));
});

test("missing, skipped, stale, reduced, duplicate or failed evidence is never green",()=>{
    for (const mutate of [
        e=>e.regression.ui_selector=selector, e=>e.regression.source_fingerprint="old",
        e=>e.summary.run="other", e=>delete e.summary.go_race, e=>e.summary.go_race=false, e=>e.summary.go_race="true",
        e=>e.unit.cases[0].status="skipped", e=>e.unit.cases[3]=e.unit.cases[2], e=>e.unit.filters=["one"],
        e=>e.unit.coverage="NO", e=>e.unit.packages=1, e=>e.summary.status="failed",e=>e.summary.javascript_tests_enabled=false,
        e=>e.uiReport.cases.push(e.uiReport.cases[0]), e=>e.uiReport.cases[0].result="Skipped",
        e=>e.coverage.source_fingerprint="stale", e=>e.release.arch="x86_64", e=>e.signed=null,
        e=>e.sessions.single.entered=false, e=>e.sessions.single.app_sha256="old",
        e=>e.sessions.sharing.frames.viewer_after_preview_close=[2,2],
        e=>e.sessions.sharing.observations=[],e=>e.sessions.dual.cleanup.after_count=1,
        ...["resources_released","configuration_unchanged","count_unchanged","primary_unchanged"].map(k=>e=>e.sessions.dual.cleanup[k]=false),
        ...["not_run","skipped","blocked","interrupted","unknown","failed"].map(status=>e=>e.checks[0].status=status)
    ]) {
        const evidence = fixture();
        mutate(evidence);
        assert.equal(judge(plan,evidence).local,"incomplete",String(mutate));
    }
});

test("a later success preserves unresolved attempts, verified new inputs are independent",()=>{
    const first = {name:"single",status:"failed",reason:"old_activation"};
    const prior = [{signature:plan.signature, failures:[first]}];
    const result = judge(plan,fixture(),prior);
    assert.equal(result.local,"incomplete");
    assert.equal(result.first_failure,first);
    assert.equal(judge(plan,fixture(),[{signature:"older",failures:[first]}]).local,"passed");
    const e = fixture();
    e.sessions.single.reason = e.checks[0].reason = "http://private.example/share?key=private";
    e.sessions.single.status = e.checks[0].status = "failed";
    assert.ok(!JSON.stringify(judge(plan,e)).includes("private"));
});


test("the earliest UI failure is preserved independently of timing order",()=>{
    const result = uiTestReport({testNodes:["slow","first"].map((name,index)=>({
        nodeType:"Test Case", nodeIdentifierURL:"test://runner/VoidDisplayUITests/Suite/"+name,
        result:"Failed", durationInSeconds:10-index
    }))},"Test Case '-[VoidDisplayUITests.Suite first]' failed (1 second).","macOS");
    assert.equal(result.cases[0].selector,"VoidDisplayUITests/Suite/slow");
    assert.equal(combineUITestReports([result]).first_failure,"VoidDisplayUITests/Suite/first");
});

function nativeFixture() {
    const e = fixture();
    e.checks.push({name:"native",status:"passed",reason:"passed"});
    const baseline = [{id:701,serial:9001,isMain:true},{id:702,serial:9002,isMain:false}];
    const mode = (width,height,refreshRate,retina) => ({width,height,refreshRate,
        pixelWidth:width*(retina ? 2 : 1),pixelHeight:height*(retina ? 2 : 1)});
    // The two reserved test serials are part of the host protocol. All desktop and process IDs are synthetic.
    const identity = {serial:4_000_932,vendor:0x3456,product:0x1234,isMain:false};
    const first = mode => ({...identity,id:703,mode});
    const second = retina => ({...identity,id:704,serial:4_000_933,mode:mode(1920,1080,60,retina)});
    const host = (hidpi,hz,shutdown,displayID) => ({
        shutdown,host_pid:2000+displayID,actual:{...identity,displayID,...mode(1920,1080,Math.round(hz),hidpi)},
        ...(shutdown === "parent_exit" ? {host_exited:true} : {hidpi,hz,child_exit:shutdown === "eof" ? 0 : -15})
    });
    e.native = {processes_exited:true,failure:null,cleanup_errors:[],cleanup:{...e.sessions.single.cleanup},scenarios:[
        host(false,60,"eof",711),host(true,60,"eof",712),host(false,60,"eof",713),
        host(false,59.94,"eof",714),host(false,120,"terminate",715),host(false,60,"parent_exit",716)
    ]};
    const scenarios = [];
    for (let index=0; index<8; index++) {
        const hiDPI = Boolean(index&4), closingFirst = Boolean(index&2), unexpectedExit = Boolean(index&1);
        const before = [...baseline,first(mode(1920,1080,60,hiDPI)),second(hiDPI)];
        scenarios.push({hiDPI,closingFirst,unexpectedExit,before,after:[...baseline,before[closingFirst ? 3 : 2]]});
    }
    let observer = 8200;
    function reading(width,height,refreshRate,isHiDPI,colorMode,automaticHiDPI) {
        const displays = [...baseline,first(mode(width,height,refreshRate,isHiDPI))];
        if (!automaticHiDPI) displays.push(second(true));
        return {id:703,hostPID:8100,descriptor:{serialNumber:identity.serial,colorMode,automaticHiDPI,
            modes:[{width,height,refreshRate,isHiDPI}]},reading:{observerPID:++observer,displays,
            wideGamut:colorMode!=="sRGB",potential:["hdr","referenceHDR"].includes(colorMode) ? 3 : 1,
            reference:colorMode==="referenceHDR" ? 3 : 0}};
    }
    e.driver = {status:"passed",baseline,final:structuredClone(baseline),scenarios,
        updates:[reading(1920,1080,60,false,"sRGB",false),reading(1920,1080,60,true,"sRGB",false),
            reading(800,1000,30,true,"sRGB",false),reading(1920,1080,60,true,"sRGB",false)],
        colors:["sRGB","displayP3","hdr","referenceHDR"].map(c=>reading(1200,800,60,c!=="sRGB",c,true))};
    return e;
}

test("native checks reject substituted scenarios, missing observations and stale readbacks",()=>{
    const p = planFor({...input,paths:["Sources/VoidDisplayRuntime/Primary.swift"]});
    for (const mutate of [
        e=>e.native.scenarios[2]=e.native.scenarios[0],e=>e.native.processes_exited=false,
        e=>e.native.scenarios[3]=e.native.scenarios[0], e=>e.native.scenarios[5].actual=null,
        e=>e.driver.scenarios=Array(8).fill(null), e=>e.driver.scenarios[7]=e.driver.scenarios[6],
        e=>e.driver.scenarios[0].after=e.driver.scenarios[2].after, e=>e.driver.final.pop(),
        e=>e.driver.updates[3]=e.driver.updates[1], e=>e.driver.updates[2].hostPID++,
        e=>e.driver.updates[0].reading.displays[2].mode.refreshRate=120,
        e=>e.driver.colors[1]=e.driver.colors[2], e=>e.driver.colors[3].reading.reference=0
    ]) {
        const e = nativeFixture();
        mutate(e);
        assert.ok(judge(p,e).errors.some(row=>row.stage==="native" && row.reason==="missing_native_readback"),String(mutate));
    }
});

test("native readbacks are separate from signed app cleanup",()=>{
    const p = planFor({...input,paths:["Sources/VoidDisplayRuntime/Primary.swift"]});
    const e = nativeFixture();
    assert.equal(judge(p,e).local,"passed");
    e.native.cleanup.primary_unchanged=false;
    const result = judge(p,e);
    assert.equal(result.local,"incomplete");
    assert.equal(result.sessions.find(s=>s.stage==="native").cleanup.primary_unchanged,false);
    assert.equal(result.sessions.find(s=>s.stage==="single").cleanup.primary_unchanged,true);
});

test("only proven pre-entry permission blockers can be resolved by a complete verified session",()=>{
    for (const [reason, event] of [["safari_remote_automation_disabled","automation_blocked_before_viewing"],
        ["screen_capture_denied","capture_blocked_before_test"]]) {
        const first = {name:"sharing",status:"blocked",reason};
        const session = {...fixture().sessions.sharing,status:"blocked",reason,observations:[event]};
        assert.equal(failedAttempt(first,session),false);
        assert.equal(failedAttempt(first,{...session,observations:[]}),true);
        assert.equal(failedAttempt(first,{...session,observations:[event,"safari_canvas_verified"]}),true);
        assert.equal(failedAttempt(first,{...session,cleanup:null}),true);
        assert.equal(failedAttempt({...first,status:"unknown"},session),true);
        const prior = [{signature:plan.signature,first,failures:[]}];
        const result = judge(plan,fixture(),prior);
        assert.equal(result.local,"passed");
        assert.equal(result.first_failure.reason,reason);
        const missing = fixture();
        missing.sessions.sharing.observations = [event];
        assert.equal(judge(plan,missing,prior).local,"incomplete");
    }
});

test("coverage, the chosen regression and its unit evidence must share a run and export",()=>{
    for (const key of ["regression","coverageSummary","coverage"]) {
        for (const change of [{run:"replaced"},{coverage_sha256:"b".repeat(64)}]) {
            const e = fixture();
            Object.assign(e[key].unit,change);
            assert.equal(judge(plan,e).local,"incomplete");
        }
    }
});

test("a measured workspace is pinned to a completed initial sample and only usable for media supplements",t=>{
    const root = process.env.AI_TMP_DIR ?? ".ai-tmp";
    mkdirSync(root,{recursive:true});
    const dir = mkdtempSync(root+"/measured.");
    t.after(()=>rmSync(dir,{recursive:true,force:true}));
    const save = (file,data)=>writeFileSync(dir+"/"+file+".json",JSON.stringify(data));
    const p=planFor({...input,focus:"media"});
    const source="b".repeat(64);
    const previous={app_sha256:app,source_fingerprint:source};
    save("plan",{target:"head",fingerprint:source});
    save("signed-runtime-summary",{...fixture().signed,...previous,revision:"head"});
    const sample={...previous,stage:"media",entered:true,reason:"missing_media_baseline",
        observations:["initial_media_measurement"],cleanup:fixture().sessions.sharing.cleanup,
        rounds:[{...previous,warmup:30,samples:[{elapsed:90}]}]};
    save("media",sample);
    assert.equal(measuredReference(p,dir,dir).kind,"measured_workspace");
    assert.throws(()=>measuredReference({...p,fingerprint:source},dir,dir));
    assert.throws(()=>measuredReference(plan,dir,dir));
    for (const change of [{rounds:[]},{app_sha256:"changed"},{cleanup:null},{entered:false}]) {
        save("media",{...sample,...change});
        assert.throws(()=>measuredReference(p,dir,dir));
    }
});

test("matching reduced counts and self-reported requirements cannot hide missing integration cases",()=>{
    for (const id of integration) {
        const e = fixture();
        e.unit.cases = e.unit.cases.filter(c=>c.id!==id);
        e.unit.required = e.unit.required.filter(c=>c!==id);
        if (id.startsWith("tap/")) e.summary.javascript_test_count--;
        assert.ok(judge(plan,e).errors.some(row=>row.stage==="unit" && row.reason===id+" missing"), id);
    }
});
