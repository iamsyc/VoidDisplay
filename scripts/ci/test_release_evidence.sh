#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=scripts/lib/contract.sh
source "${BASH_SOURCE[0]%/*}/../lib/contract.sh"
cd "$TOOL_ROOT"
mkdir -p "$AI_TMP_DIR"
dir="$(mktemp -d "$AI_TMP_DIR/release-summaries.XXXXXX")"
trap 'rm -rf -- "$dir"' EXIT
mkdir "$dir/verify"
node --input-type=module - "$dir" <<'NODE'
import {strict as assert} from "node:assert";
import {createHash} from "node:crypto";
import {renameSync,writeFileSync,readFileSync} from "node:fs";
import {releaseBase,readEvidence,releaseVerdict,assets,publishAssets,assetDigests,verifyPublicSummaries} from "./scripts/lib/release_evidence.mjs";
const target="a".repeat(40), tag="v1.2.3", later="b".repeat(40);
const jobs = ["build-dmg (arm64)","build-dmg (intel64)","publish-github-release"];
function run(id,path,head_sha,names,event="push") {
    const ok={status:"completed",conclusion:"success",run_attempt:2,head_sha};
    return {...ok,id,path:".github/workflows/"+path+".yml",event,head_branch:"main",jobs:names.map(name => ({...ok,name}))};
}
const publication={status:"published",target_sha:target,tag,repository:"iamsyc/VoidDisplay",attempt:2,run:2};
const push={...run(2,"release",target,jobs),publish:publication};
const recovery={...run(2,"release",later,jobs,"workflow_dispatch"),publish:publication};
const skipped=run(3,"release",later,[]);
const ci=run(1,"ci",target,["ci-gate"]);
const release={tag_name:tag,published_at:"date",draft:false,prerelease:false,
    assets:["arm64","intel64"].flatMap(l=>assets(tag,l)).map(name=>({name,size:20}))};
publication.asset_sha256=Object.fromEntries(release.assets.map(({name})=>[name,createHash("sha256").update("fixture").digest("hex")]));
const input={target,tag,tagSHA:target,onMain:true,ci:[ci],runs:[push],release,verified:{arm64:true,intel64:true}};
for (const runs of [[push],[recovery],[skipped,push]]) assert.equal(releaseVerdict({...input,runs}).passed,true);
for (const changes of [
    {onMain:false},{tagSHA:later},{runs:[skipped]},{ci:[{...ci,head_sha:later}]},
    {ci:[ci,{...ci,run_attempt:3,status:"in_progress"}]},{ci:[ci,{...ci,id:4,status:"queued"}]},
    {runs:[{...recovery,publish:{...publication,target_sha:later}}]},
    {runs:[{...push,publish:{...publication,attempt:1}}]},
    {runs:[{...push,conclusion:"cancelled"}]},{runs:[{...push,jobs:push.jobs.slice(1)}]},
    {release:{...release,prerelease:true}},{release:{...release,draft:true}},
    {verified:{arm64:true,intel64:false}},{release:{...release,assets:release.assets.slice(0,5)}}
]) assert.equal(releaseVerdict({...input,...changes}).passed,false,JSON.stringify(changes));
assert.equal(releaseVerdict({...input,verified:{}}).conclusion,"published_delivery_unverified");
const dir = process.argv[2];
const fail = fields => { throw Object.assign(new Error("private command data"),fields); };
for (const [command,expected,history] of [
    [() => fail({code:"ENOENT",path:"gh"}),"gh_unavailable","gh_unavailable"],
    [() => fail({code:"ETIMEDOUT"}),"repository_timeout","release_history_timeout"],
    [() => '{"private":true}',"repository_not_public","repository_not_public"]
]) {
    assert.deepEqual(releaseBase(target,null,command),{base:null,reason:history});
    const result=readEvidence(target,tag,dir,command);
    assert.equal(result.issues.repository,expected);
    assert.equal(result.passed,false);
    assert.ok(!JSON.stringify(result).includes("private command data"));
}
assert.equal(releaseBase(target,null,tool => tool==="git" ? "true" : '{"private":false}').reason,"shallow_history");

// A successful recovery was rerun under the same ID and skipped. Its summary is on the second page.
const start="2026-01-02T01:00:00Z",end="2026-01-02T01:05:00Z";
const rerun={...run(2,"release",later,[],"workflow_dispatch"),run_attempt:3};
const summaryArtifact={id:47,name:"release-publish-summary",expired:false,created_at:end};
let expired=false, downloaded=false, successful=false;
function offline(tool,args,timeout) {
    if (tool==="curl") {
        if (successful) {
            writeFileSync(args.at(-2),readFileSync(dir+"/"+args.at(-1).split("/").at(-1)));
            return "";
        }
        if (args.at(-1).includes("-arm64.")) fail({status:28});
        writeFileSync(args.at(-2),"fixture");
        return "";
    }
    if (tool.endsWith("/scripts/release/verify.sh")) {
        assert.ok(timeout>0);
        if (successful) {
            const name=assets(tag,args[args.indexOf("--label")+1]).at(-1);
            writeFileSync(args[1]+"/"+name,readFileSync(dir+"/"+name));
            return "";
        }
        const summary=args[1]+"/"+assets(tag,"intel64").at(-1);
        writeFileSync(summary,JSON.stringify({status:"failed",reason:"attestation_failed",detail:"private command data"}));
        fail({status:1});
    }
    if (tool==="unzip") {
        assert.ok(downloaded);
        return JSON.stringify(publication);
    }
    assert.equal(tool,"gh");
    const endpoint=args.at(-1).split("?")[0].slice("repos/iamsyc/VoidDisplay".length);
    const paginated=(...pages)=>{
        assert.ok(args.includes("--paginate") && args.includes("--slurp"));
        return JSON.stringify(pages);
    };
    switch (endpoint) {
    case "": return '{"private":false}';
    case "/commits/"+encodeURIComponent("refs/tags/"+tag): return JSON.stringify({sha:target});
    case "/compare/"+target+"...main": return '{"status":"ahead"}';
    case "/releases/tags/"+tag: return JSON.stringify({...release,published_at:start});
    case "/actions/workflows/ci.yml/runs": return paginated({workflow_runs:[ci]});
    case "/actions/runs/1/attempts/2/jobs": return paginated({jobs:ci.jobs});
    case "/actions/workflows/release.yml/runs": return paginated({workflow_runs:[skipped]},{workflow_runs:[rerun]});
    case "/actions/runs/2/attempts/3/jobs": return paginated({jobs:[]});
    case "/actions/runs/2/attempts/2": return JSON.stringify(recovery);
    case "/actions/runs/2/attempts/2/jobs": return paginated({jobs:recovery.jobs.map(j=>({...j,started_at:start,completed_at:end}))});
    case "/actions/runs/2/attempts/1": return JSON.stringify({...rerun,run_attempt:1});
    case "/actions/runs/2/attempts/1/jobs": return paginated({jobs:[]});
    case "/actions/runs/2/artifacts": return paginated({artifacts:[{...summaryArtifact,id:46,created_at:"2025"}]},
        {artifacts:[{...summaryArtifact,expired}]});
    case "/actions/artifacts/47/zip": downloaded=true; return "mock archive";
    default: assert.fail(endpoint);
    }
}
const actual=readEvidence(target,tag,dir,offline);
assert.equal(actual.main_ci.passed,true);
assert.deepEqual(actual.release_workflow,{id:2,attempt:2,status:"completed",conclusion:"success",passed:true});
assert.deepEqual(actual.downloads.map(d=>d.reason),["download_timeout","attestation_failed"]);
assert.equal(actual.conclusion,"published_delivery_unverified");
assert.ok(!JSON.stringify(actual).includes("private command data"));
expired=true;
downloaded=false;
const unavailable=readEvidence(target,tag,dir,offline);
assert.equal(unavailable.release_workflow.passed,false);
assert.equal(unavailable.issues.release_workflow,"publish_summary_expired");
assert.equal(downloaded,false);
for (const [label,arch] of [["intel64","x86_64"],["arm64","arm64"]]) {
    const [dmg,checksum,sbom,build,verify] = assets(tag,label);
    const summary = {tag,label,arch,status:"passed",signing:"ad_hoc",dmg,checksum,sbom,version:"1.2.3",
        sha256:createHash("sha256").update("image").digest("hex"),
        bundle_id:"com.developerchen.voiddisplay",attestation_required:true};
    const save = (path,value) => writeFileSync(dir+"/"+path,JSON.stringify(value));
    writeFileSync(dir+"/"+dmg,"image");
    writeFileSync(dir+"/"+checksum,summary.sha256+"  "+dmg+"\n");
    save(sbom,{"name":"VoidDisplay.app"});
    for (const name of [build,verify,"verify/"+verify]) save(name,summary);
    assert.ok(verifyPublicSummaries(dir,tag,label));
    for (const [file,field] of [[build,"sha256"],[verify,"status"],[verify,"label"],[build,"arch"],
        [verify,"attestation_required"],["verify/"+verify,"tag"]]) {
        save(file,{...summary,[field]:"incorrect"});
        assert.equal(verifyPublicSummaries(dir,tag,label),false);
        save(file,summary);
    }
}
const files = publishAssets(dir,tag);
assert.equal(files.length,10);
for (const file of files) {
    renameSync(file,file+".missing");
    assert.throws(()=>publishAssets(dir,tag));
    renameSync(file+".missing",file);
    const original = readFileSync(file);
    writeFileSync(file,"");
    assert.throws(()=>publishAssets(dir,tag));
    writeFileSync(file,original);
}
for (const file of files.filter(file=>file.endsWith(".sha256") || file.endsWith("summary.json"))) {
    const original = readFileSync(file);
    writeFileSync(file,"{}");
    assert.throws(()=>publishAssets(dir,tag));
    writeFileSync(file,original);
}
assert.deepEqual(publishAssets(dir,tag),files);
expired=false;
successful=true;
publication.asset_sha256=assetDigests(files);
assert.equal(readEvidence(target,tag,dir,offline).passed,true);
for (const path of files) {
    const original = readFileSync(path);
    writeFileSync(path,Buffer.concat([original,Buffer.from(" ")]));
    const result=readEvidence(target,tag,dir,offline);
    assert.equal(result.passed,false);
    assert.equal(result.issues[path.includes("-arm64.")?"arm64":"intel64"], "publish_digest_mismatch");
    writeFileSync(path,original);
}
writeFileSync(process.env.AI_TMP_DIR+"/release-fixtures.json",JSON.stringify({
    status:"passed",cases:["publish","recovery","missing_architecture","asset_preflight"]
}));
console.log("Release, recovery, skip, target, attempts, architecture and attestation fixtures passed.");
NODE
