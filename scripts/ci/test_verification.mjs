import assert from "node:assert/strict";
import test from "node:test";
import {behavior, scope, selectBase, attemptVerdict, reconcile} from "../lib/verification.mjs";
import {tapResults, goResults, checkSwift, swiftFilter} from "../lib/test_results.mjs";

const passed = id => ({id,status:"passed",fingerprint:"new"});

test("suite lists match suite and module names, never Swift source locations", () => {
    const discovery = ["Mod.FirstTests/a()", "Mod.SecondSuite/b()", "Mod.OtherTests/c()", "FirstTests.Test/d()"];
    for (const filter of ["FirstTests|SecondSuite", "(FirstTests|SecondSuite)", "(?:FirstTests|SecondSuite)"]) {
        const pattern = new RegExp(swiftFilter(filter));
        assert.equal(pattern.test("Mod.OtherTests/c()/FirstTests.swift:5:1"), false);
        const required = [discovery[0], discovery[1], discovery[3]];
        const result = checkSwift("targeted", required.map(passed), discovery, [filter]);
        assert.deepEqual(result.required, required);
        assert.deepEqual(result.errors, []);
    }
    for (const regex of ["FirstTests/a|OtherTests/c", "^Mod\\.", "(?:RequestedSuite)/sharedName"]) {
        assert.equal(swiftFilter(regex), regex);
    }
});

test("removal cannot be satisfied by the basic suite or a merged parameter record", () => {
    const missing = reconcile(behavior.removal, [passed(behavior.removal[0])]);
    for (const suite of ["RemovalReadbackTests","RemovalRecoveryTests"]) {
        assert.ok(missing.some(m => m.id.includes(suite) && m.reason === "missing"));
    }
    assert.equal(missing.filter(m => m.id.includes("RemovalReadbackTests")).length, 2);
    assert.equal(reconcile(behavior.removal, behavior.removal.map(passed)).length, 0);
    assert.ok(checkSwift("full", [], [], []).required.includes(behavior.external[0]));
});

test("each isolated role supplies separate save and reset evidence", () => {
    const required = behavior.configuration.filter(name => /Rejects(CrossRun|DanglingDaily)/.test(name));
    assert.equal(required.length,4);
    for (const id of required) {
        assert.deepEqual(reconcile(required, required.filter(item=>item!==id).map(passed)),[{id,reason:"missing"}]);
    }
});

test("duplicate, skipped, stale and mismatched observations cannot satisfy an obligation", () => {
    const p = passed("a");
    for (const rows of [[p,p], [{...p,status:"skipped"}], [{...p,status:"pending"}], [{...p,fingerprint:"old"}], []]) {
        assert.ok(reconcile(["a"], rows,"new").length);
    }
    const mixed = checkSwift("targeted", [p], ["a","b"], ["a","b","absent"]);
    assert.ok(mixed.errors.some(e => e.id === "absent"));
    assert.deepEqual(reconcile(mixed.required,[p]), [{id:"b",reason:"missing"}]);
});

test("Node TAP requires contiguous numbering, a plan and matching totals, including skips", () => {
    const tap = "ok 1 - example\nok 2 - blocked # SKIP\n1..2\n# tests 2\n";
    assert.equal(tapResults(tap)[1].status, "skipped");
    for (const invalid of [tap.slice(0,-3), tap.replace("# tests 2","# tests 3"), tap.replace("ok 2","ok 1"),
        tap.replace("1..2",""), tap + "1..2\n", "Bail out!\n"+tap]) {
        assert.throws(() => tapResults(invalid));
    }
});

test("Go requires terminal records for each package and each started test", () => {
    const log = [["start"],["run","Same"],["pass","Same"],["pass"]].map(([Action,Test]) =>
        JSON.stringify({Package:"example/relay",Action,Test}));
    assert.equal(goResults(log.join("\n")).filter(c => c.package).length,1);
    for (const at of [0,1,2,3]) assert.throws(() => goResults(log.filter((_,i) => i !== at).join("\n")));
});

test("only verified, resolved, pre-entry setup failures can be superseded", () => {
    const blocked = {status:"environment_blocked",entered:false,resolved:true};
    for (const status of ["failed","unknown","cancelled","skipped"]) {
        const verdict = attemptVerdict([{status},passed("case")]);
        assert.equal(verdict.first.status,status);
        assert.equal(verdict.passed,false);
    }
    assert.equal(attemptVerdict([blocked,passed("case")]).passed,true);
    assert.equal(attemptVerdict([{...blocked,entered:true},passed("case")]).passed,false);
    assert.equal(attemptVerdict([{...blocked,resolved:false},passed("case")]).passed,false);
});

test("an already published target, aliases and a final version bump cannot hide earlier changes", () => {
    const ancestor = (a,b) => a <= b && a !== 9;
    const releases = [1,2,3,3,9].map((commit,i) => ({commit,tag_name:"v"+i,public:true,published_at:"today"}));
    for (const requested of [null, "v0","v1","v2","v3","v4","other"]) {
        const {base} = selectBase(3,releases,ancestor,requested);
        assert.equal(base,requested === "v0" ? 1 : !requested || requested === "v1" ? 2 : null);
        const risks = scope(base ? ["Sources/VoidDisplayRuntime/Primary.swift", "README.md"] : null);
        assert.ok(risks.display);
    }
    assert.equal(selectBase(3,releases.map(r => ({...r,prerelease:true})),ancestor).base,null);
    assert.equal(selectBase(3,releases,(a,b) => a===b || b===3).base,null);
    assert.deepEqual(Object.keys(scope(["Package.swift"])), ["display","media","release"]);
});

test("test-only changes do not opt a candidate into unrelated hardware",()=>{
    assert.deepEqual(scope(["UITests/Foo.swift","Tests/VoidDisplaySharingTests/Peer.swift","scripts/dev/accept_candidate.sh"]),{});
    assert.ok(scope(["Sources/VoidDisplaySharing/Peer.swift","UITests/Foo.swift"]).media);
});

test("release helpers select release and relay tests alone do not require hardware", () => {
    for (const helper of ["release", "release_binaries", "architecture"]) {
        const file = "scripts/lib/" + helper + ".sh";
        assert.deepEqual(scope([file]), {release:file});
    }
    assert.deepEqual(scope(["Tools/VoidDisplayRelay/internal/relay/room_rtp_test.go"]), {});
});
