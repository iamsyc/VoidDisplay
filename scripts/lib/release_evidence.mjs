import {createHash} from "node:crypto";
import {execFileSync} from "node:child_process";
import {lstatSync,copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, statSync, writeFileSync} from "node:fs";
import {basename, resolve} from "node:path";
import {parseArgs} from "node:util";
import {fileURLToPath} from "node:url";
import {selectBase} from "./verification.mjs";

const repository = "iamsyc/VoidDisplay";
const labels = {arm64:"arm64",intel64:"x86_64"};
const validTag = /^v\d+\.\d+\.\d+$/;
const success = item => item?.status === "completed" && item.conclusion === "success";
const newest = (a,b) => b.id - a.id || b.run_attempt - a.run_attempt;
const runIdentity = run => run && ({id:run.id,attempt:run.run_attempt,status:run.status,conclusion:run.conclusion});
const validJob = (run,name) => {
    const jobs = run.jobs?.filter(j => j.name === name && j.run_attempt === run.run_attempt && j.head_sha === run.head_sha) ?? [];
    return jobs.length === 1 && success(jobs[0]);
};
export const assets = (tag,label) => [".dmg",".dmg.sha256",".dmg.spdx.json",".dmg.summary.json",".verify-summary.json"]
    .map(ext => `VoidDisplay-${tag}-${label}${ext}`);

export function releaseVerdict({target,tag,tagSHA,onMain,release,ci=[],runs=[],verified={},issues={}}) {
    const main = ci.filter(r => r.path === ".github/workflows/ci.yml" && r.event === "push" &&
        r.head_branch === "main" && r.head_sha === target).sort(newest)[0];
    const ciPassed = onMain === true && success(main) && validJob(main,"ci-gate");
    const actual = runs.filter(r => r.path === ".github/workflows/release.yml" && r.head_branch === "main" &&
        (r.event === "workflow_dispatch" || (r.event === "push" && r.head_sha === target)) &&
        r.publish?.repository === repository && r.publish.tag === tag && r.publish.target_sha === target &&
        r.publish.status === "published" && r.publish.attempt === r.run_attempt && r.publish.run === r.id).sort(newest)[0];
    const workflowPassed = success(actual) && ["build-dmg (arm64)","build-dmg (intel64)","publish-github-release"]
        .every(name => validJob(actual,name));
    const published = release?.tag_name === tag && Boolean(release.published_at) && release.draft === false && release.prerelease === false;
    const downloads = Object.keys(labels).map(label => {
        const missing = assets(tag,label).filter(name => !release?.assets?.some(a => a.name === name && a.size > 0));
        const passed = published && !missing.length && verified[label] === true;
        const reason = !published ? issues.repository ?? issues.release ?? "not_public_stable_release" :
            missing.length ? "missing_assets" : issues[label] ?? "download_unverified";
        return {label,missing,verified:passed,reason:passed ? undefined : reason};
    });
    const passed = published && tagSHA === target && ciPassed && workflowPassed && downloads.every(d => d.verified);
    return {target,tag,tag_matches:tagSHA === target, published,issues,main_ci:{...runIdentity(main),passed:ciPassed},
        release_workflow:{...runIdentity(actual),passed:workflowPassed},downloads,passed,
        conclusion:passed ? "verified" : published ? "published_delivery_unverified" : "unverified"};
}

const execute = (tool,args,timeout=30000) => execFileSync(tool,args,{
    stdio:["ignore","pipe","pipe"],maxBuffer:32*1024*1024,timeout
});
const api = (command,path="",...flags) => JSON.parse(command("gh",
    ["api","--hostname","github.com",...flags,"repos/"+repository+path]));
const pages = (command,path,key) => api(command,path,"--paginate","--slurp").flatMap(page => key ? page[key] : page);
function failureReason(error,stage) {
    if (error.code === "ETIMEDOUT" || (stage === "download" && error.status === 28)) return stage+"_timeout";
    if (error.code === "ENOENT" && error.path === "gh") return "gh_unavailable";
    return stage+"_failed";
}

export function releaseBase(target,requested,command=execute) {
    const git = (...args) => command("git",args).toString().trim();
    let stage = "release_history";
    try {
        if (api(command).private !== false) return {base:null,reason:"repository_not_public"};
        if (git("rev-parse","--is-shallow-repository") !== "false") return {base:null,reason:"shallow_history"};
        const list = pages(command,"/releases?per_page=100");
        const stable = list.filter(r => validTag.test(r.tag_name) && r.draft === false && r.prerelease === false && r.published_at);
        // Read remote tag objects in one request, peeling annotated tags to their commits.
        const refs = new Map(git("ls-remote","--tags","https://github.com/"+repository+".git").split("\n")
            .map(row => row.split("\t")).map(([sha,ref]) => [ref,sha]));
        stage = "tag_history";
        const eligible = stable.map(r => {
            const ref = "refs/tags/"+r.tag_name;
            const commit = refs.get(ref+"^{}") ?? refs.get(ref);
            if (!commit || git("cat-file","-t",commit) !== "commit") throw new Error("tag unresolved");
            return {...r,commit,public:true};
        });
        const ancestor = (older,newer) => {
            try { git("merge-base","--is-ancestor",older,newer); return true; }
            catch (e) { if (e.status === 1) return false; throw e; }
        };
        return selectBase(target,eligible,ancestor,requested);
    } catch (error) { return {base:null,reason:failureReason(error,stage)}; }
}

function jobs(command,run) {
    return pages(command,`/actions/runs/${run.id}/attempts/${run.run_attempt}/jobs?per_page=100`,"jobs");
}

// The run list only describes the latest attempt. A rerun after publication can skip all three jobs.
function publishingRun(command,{target,tag,release,issues},out) {
    const runs = pages(command,"/actions/workflows/release.yml/runs?branch=main&per_page=100","workflow_runs");
    for (const latest of runs.sort(newest)) {
        if (latest.event === "push" && latest.head_sha !== target) continue;
        if (latest.created_at > release?.published_at || latest.updated_at < release?.published_at) continue;
        for (let n=latest.run_attempt; n>0; n--) {
            const run = n === latest.run_attempt ? latest : api(command,`/actions/runs/${latest.id}/attempts/${n}`);
            if (run.id !== latest.id || run.head_sha !== latest.head_sha || run.run_attempt !== n) {
                issues.release_workflow = "attempt_identity_mismatch";
                continue;
            }
            run.jobs = jobs(command,run);
            if (!validJob(run,"publish-github-release")) continue;
            const job = run.jobs.find(j => j.name === "publish-github-release" && j.run_attempt === n);
            const artifacts = pages(command,`/actions/runs/${run.id}/artifacts?per_page=100`,"artifacts").filter(a =>
                a.name === "release-publish-summary" && a.created_at >= job.started_at && a.created_at <= job.completed_at);
            if (artifacts.length !== 1 || artifacts[0].expired !== false) {
                issues.release_workflow = artifacts.length === 1 ? "publish_summary_expired" : "publish_summary_unresolved";
                continue;
            }
            // Names repeat across attempts. Fetch the exact archive without extracting other files.
            const archive = mkdtempSync(out+"/publish-")+"/summary.zip";
            writeFileSync(archive,command("gh",["api","--hostname","github.com",
                `repos/${repository}/actions/artifacts/${artifacts[0].id}/zip`]));
            const summary = JSON.parse(command("unzip",["-p",archive,"publish-summary.json"]));
            if (summary.target_sha !== target || summary.tag !== tag || summary.repository !== repository ||
                summary.status !== "published") continue;
            delete issues.release_workflow;
            return [{...run,publish:{...summary,run:run.id,attempt:n}}];
        }
    }
    issues.release_workflow ??= "publishing_attempt_not_found";
    return [];
}

export function assetDigests(files) {
    return Object.fromEntries(files.map(file=>[basename(file),createHash("sha256").update(readFileSync(file)).digest("hex")]));
}

export function publishAssets(dir,tag) {
    if (!validTag.test(tag)) throw new Error("Invalid release tag");
    return Object.keys(labels).flatMap(label => {
        const files = assets(tag,label).map(name=>resolve(dir,name));
        for (const path of files) {
            const info = lstatSync(path);
            if (!info.isFile() || !info.size) throw new Error("Invalid release file: "+path);
        }
        if (!verifySummaries(dir,tag,label,false)) throw new Error("Release metadata mismatch: "+label);
        return files;
    });
}

export function verifyPublicSummaries(dir,tag,label) {
    return verifySummaries(dir,tag,label,true);
}

function verifySummaries(dir,tag,label,downloaded) {
    const [dmg,checksum,sbom,buildName,verification] = assets(tag,label);
    const read = file => JSON.parse(readFileSync(dir + "/" + file,"utf8"));
    const build = read(buildName), reports = [read(verification)];
    if (downloaded) reports.push(read("verify/" + verification));
    const hash = createHash("sha256").update(readFileSync(dir + "/" + dmg)).digest("hex");
    return readFileSync(dir+"/"+checksum,"utf8").trimEnd() === hash+"  "+dmg &&
        [build,...reports].every(s => s.status === "passed" && s.tag === tag && s.arch === labels[label] &&
        s.label === label && s.dmg === dmg && s.sbom === sbom && s.signing === "ad_hoc") &&
        build.sha256 === hash && build.checksum === checksum &&
        reports.every(s => s.attestation_required === true &&
            s.bundle_id === "com.developerchen.voiddisplay" && "v"+s.version === tag);
}

function verifyDownload(command,tag,label,out,expected) {
    const dir = mkdtempSync(`${out}/${label}-`);
    const copy = dir+"/verify";
    mkdirSync(copy);
    for (const file of assets(tag,label)) {
        command("curl",["--fail","--location","--proto","=https","--max-time","120","--output",dir+"/"+file,
            `https://github.com/${repository}/releases/download/${tag}/${file}`],125000);
        if (!statSync(dir+"/"+file).size) return "empty_asset";
        if (!expected?.[file] || assetDigests([dir+"/"+file])[file] !== expected[file]) return "publish_digest_mismatch";
        if (file.includes(".dmg")) copyFileSync(dir+"/"+file,copy+"/"+file);
    }
    try {
        command(process.env.TOOL_ROOT+"/scripts/release/verify.sh",["--assets-dir",copy,"--tag",tag,"--label",label,
            "--arch",labels[label],"--repository",repository,"--require-attestation","true"],300000);
    } catch (error) {
        if (error.code !== "ETIMEDOUT") {
            const summary = copy+"/VoidDisplay-"+tag+"-"+label+".verify-summary.json";
            if (existsSync(summary)) {
                try {
                    const {reason,status} = JSON.parse(readFileSync(summary,"utf8"));
                    if (status === "failed" && typeof reason === "string" && /^[a-z][a-z_]{1,63}$/.test(reason)) return reason;
                } catch { return "invalid_summary"; }
            }
        }
        return failureReason(error,"verification");
    }
    try { return verifyPublicSummaries(dir,tag,label) ? null : "summary_mismatch"; }
    catch { return "invalid_summary"; }
}

export function readEvidence(target,tag,out,command=execute) {
    const issues = {};
    const info = {target,tag,verified:{},issues};
    const read = (stage,action) => {
        try { return action(); }
        catch (error) { issues[stage] = failureReason(error,stage); }
    };
    if (read("repository",() => api(command))?.private !== false) {
        issues.repository ??= "repository_not_public";
        return releaseVerdict(info);
    }
    const resolveTag = () => api(command,"/commits/"+encodeURIComponent("refs/tags/"+tag)).sha;
    info.tagSHA = read("tag",resolveTag);
    info.onMain = read("main_history",() => ["ahead","identical"].includes(api(command,`/compare/${target}...main`).status));
    info.release = read("release",() => api(command,"/releases/tags/"+tag));
    info.ci = read("main_ci",() => pages(command,
        `/actions/workflows/ci.yml/runs?branch=main&event=push&head_sha=${target}&per_page=100`,"workflow_runs")) ?? [];
    const main = info.ci.sort(newest)[0];
    if (main) main.jobs = read("ci_jobs",() => jobs(command,main)) ?? [];
    else issues.main_ci ??= "main_ci_not_found";
    info.runs = read("release_workflow",() => publishingRun(command,info,out)) ?? [];
    if (releaseVerdict(info).published) {
        for (const label of Object.keys(labels)) {
            try {
                const reason = verifyDownload(command,tag,label,out,info.runs[0]?.publish?.asset_sha256);
                if (reason) issues[label] = reason;
                info.verified[label] = !reason;
            } catch (error) { issues[label] = failureReason(error,"download"); }
        }
        if (read("tag",resolveTag) !== info.tagSHA) {
            info.tagSHA = null;
            issues.tag ??= "tag_changed";
        }
    }
    return releaseVerdict(info);
}

if (existsSync(process.argv[1] ?? "") && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
    const {values} = parseArgs({options:{tag:{type:"string"},base:{type:"string"},target:{type:"string"},"out-dir":{type:"string"}}});
    const target = execute("git",["rev-parse","--verify","--end-of-options",(values.target ?? "HEAD")+"^{commit}"]).toString().trim();
    if (!values.tag) {
        console.log(JSON.stringify(releaseBase(target,values.base)));
    } else {
        if (!validTag.test(values.tag) || values.base) throw new Error("Use --tag vX.Y.Z with optional --target commit.");
        const root = resolve(values["out-dir"] ?? process.env.AI_TMP_DIR+"/release-readback");
        mkdirSync(root,{recursive:true});
        const out = mkdtempSync(root+"/"+values.tag+"-");
        const result = readEvidence(target,values.tag,out);
        writeFileSync(out+"/release-evidence.json",JSON.stringify(result,null,2)+"\n");
        console.log(JSON.stringify(result,null,2));
        if (!result.passed) process.exitCode = 1;
    }
}
