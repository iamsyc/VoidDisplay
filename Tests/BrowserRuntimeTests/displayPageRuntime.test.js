"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");
const { loadBrowserRuntimeModules } = require("./runtimeTestSupport");

function startRuntime(request) {
    const runtime = loadBrowserRuntimeModules("displayPageConnection", "displayPageUI");
    const sockets = [];
    const timers = new Set();
    let click;
    class FakeSocket {
        static CONNECTING = 0;
        static OPEN = 1;
        constructor(url) {
            assert.ok(url.endsWith("__SIGNAL_PATH__"));
            this.handlers = {};
            sockets.push(this);
        }
        addEventListener(name, callback) { this.handlers[name] = callback; }
        close() {}
    }
    const retry = { hidden: true, addEventListener(name, handler) { assert.equal(name, "click"); click = handler; } };
    let streaming, visible;
    const window = {
        VoidDisplayBrowser: {
            ...runtime,
            codec: { isCodecRequirementError: () => false },
            peer: { createDisplayPagePeer: options => { streaming = options.onStreamingStarted; return { close() {} }; } }
        },
        document: { visibilityState: "visible", addEventListener(name, handler) {
            if (name === "visibilitychange") visible = handler;
        }, querySelector: () => null, getElementById: id => ({
            "voiddisplay-bootstrap": { textContent: '{"iceServers":[]}' }, "retry-btn": retry
        })[id] },
        navigator: { wakeLock: { request } }, WebSocket: FakeSocket, RTCPeerConnection() {}, AbortSignal,
        location: { protocol: "http:", host: "localhost:8089", pathname: "/display/5/capability" },
        addEventListener() {}, fetch: async () => ({status: 200}),
        setTimeout(callback) { timers.add(callback); return callback; },
        clearTimeout(callback) { timers.delete(callback); }
    };
    const file = path.resolve(__dirname, "../../Sources/VoidDisplaySharing/Resources/displayPageRuntime.js");
    vm.runInNewContext(fs.readFileSync(file, "utf8"), { messages: { en: {} }, window }, { filename: file });
    return { sockets, timers, retry, click, visible, streaming: () => streaming() };
}

test("runtime retry button reconnects exactly once after a dropped connection", async () => {
    let requests = 0, releases = 0;
    const { sockets, timers, retry, click, streaming } = startRuntime(async () => {
        requests++;
        return { async release() { releases++; } };
    });
    assert.equal(sockets.length, 1);
    assert.equal(retry.hidden, true);
    streaming();
    await Promise.resolve();
    assert.equal(requests, 1);
    sockets[0].handlers.close();
    assert.equal(releases, 1);
    assert.equal(retry.hidden, false);
    assert.equal(timers.size, 1);
    await click();
    assert.equal(sockets.length, 2);
    assert.equal(retry.hidden, true);
    assert.equal(requests, 1);
    streaming();
    await Promise.resolve();
    assert.equal(requests, 2);
    sockets[0].handlers.close();
    assert.equal(timers.size, 0);
    assert.equal(releases, 1);
});

for (const order of [[0, 1], [1, 0]]) {
    test("reconnect releases only stale wake locks before disconnect, delivery " + order, async () => {
        const pending = [];
        const releases = [0, 0];
        const { sockets, click, streaming, visible } = startRuntime(() =>
            new Promise(resolve => pending.push(resolve)));
        visible();
        assert.equal(pending.length, 0);
        streaming();
        visible();
        sockets[0].handlers.close();
        await click();
        visible();
        assert.equal(pending.length, 1);
        streaming();
        visible();
        assert.equal(pending.length, 2);
        for (const index of order) {
            pending[index]({ async release() { releases[index]++; } });
            await new Promise(resolve => setImmediate(resolve));
            visible();
            assert.equal(pending.length, 2);
            assert.deepEqual(releases, [Number(index === 0 || order[0] === 0), 0]);
        }
        sockets[1].handlers.close();
        assert.deepEqual(releases, [1, 1]);
    });
}
