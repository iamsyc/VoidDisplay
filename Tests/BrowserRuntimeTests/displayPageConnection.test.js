"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { loadBrowserRuntimeModules } = require("./runtimeTestSupport");

const { connection } = loadBrowserRuntimeModules("displayPageConnection");

test("reconnectDelayAt caps exponential retry delays at the final value", () => {
    const delays = [250, 500, 1000, 2000, 4000];
    assert.equal(connection.reconnectDelayAt(delays, 0), 250);
    assert.equal(connection.reconnectDelayAt(delays, 3), 2000);
    assert.equal(connection.reconnectDelayAt(delays, 20), 4000);
});

test("connection start reports a missing WebSocket without starting a peer", () => {
    const statusUpdates = [];
    const overlayVisibility = [];
    let peerStartCount = 0;
    let beforeUnloadHandler = null;
    const controller = connection.createDisplayPageConnection({
        windowObject: {
            WebSocket: undefined,
            RTCPeerConnection: function RTCPeerConnection() {},
            addEventListener(eventName, handler) {
                assert.equal(eventName, "beforeunload");
                beforeUnloadHandler = handler;
            }
        },
        signalPath: "/signal/5",
        bootstrap: { iceServers: [] },
        ui: {
            t: (key) => key,
            setRetryAvailable() {},
            setConnectionStatus: (...args) => statusUpdates.push(args),
            setLoadingOverlayVisible: (visible) => overlayVisibility.push(visible)
        },
        codec: {},
        statsAPI: {},
        peerAPI: {
            createDisplayPagePeer: () => ({
                addIceCandidate: async () => false,
                applyAnswer: async () => false,
                close() {},
                async start() {
                    peerStartCount += 1;
                }
            })
        }
    });

    controller.start();

    assert.equal(typeof beforeUnloadHandler, "function");
    assert.equal(peerStartCount, 0);
    assert.deepEqual(statusUpdates, [["overlayWebSocketRequiredTitle", "overlayWebSocketRequiredBody"]]);
    assert.deepEqual(overlayVisibility, [false]);
});

function makeConnectionHarness({ fetchPage = async () => ({ status: 200 }), startPeer = async () => {}, applyAnswer = async () => true } = {}) {
    const sockets = [];
    const timers = new Map();
    const requests = [];
    const statusUpdates = [];
    let nextTimerID = 1;
    let peerOptions;
    let peerCloseCount = 0;
    let overlayVisible = false;
    class FakeSocket {
        static CONNECTING = 0;
        static OPEN = 1;
        constructor(url) {
            this.url = url;
            this.readyState = FakeSocket.CONNECTING;
            this.listeners = {};
            sockets.push(this);
        }
        addEventListener(name, handler) { this.listeners[name] = handler; }
        send() {}
        openAndReady(isHDR = false) {
            this.emit("open");
            return this.emit("message", { data: JSON.stringify({ type: "ready", sourceVideoSpec: { isHDR } }) });
        }
        emit(name, payload) {
            if (name === "open") this.readyState = FakeSocket.OPEN;
            if (name === "close") this.readyState = 3;
            return this.listeners[name]?.(payload);
        }
        close() { return this.emit("close"); }
    }
    const controller = connection.createDisplayPageConnection({
        windowObject: {
            WebSocket: FakeSocket,
            RTCPeerConnection() {},
            AbortSignal,
            location: { protocol: "http:", host: "localhost:8089", pathname: "/display/5/capability" },
            addEventListener() {},
            setTimeout(callback) { const id = nextTimerID++; timers.set(id, callback); return id; },
            clearTimeout(id) { timers.delete(id); },
            async fetch(path, options) { requests.push({ path, options }); return fetchPage(); }
        },
        signalPath: "/signal/5/capability",
        bootstrap: { iceServers: [] },
        ui: {
            t: (key) => key,
            setRetryAvailable() {},
            setConnectionStatus: (...args) => statusUpdates.push(args),
            setLoadingOverlayVisible: (visible) => { overlayVisible = visible; },
            setProgressOverlay: (...args) => { statusUpdates.push(args); overlayVisible = true; }
        },
        codec: { isCodecRequirementError: () => false },
        statsAPI: {},
        peerAPI: {
            createDisplayPagePeer(options) {
                peerOptions = options;
                return { close() { peerCloseCount++; }, start: startPeer, applyAnswer, addIceCandidate: async () => true };
            }
        }
    });
    return {
        controller, sockets, timers, requests, statusUpdates,
        getPeerOptions: () => peerOptions,
        peerCloseCount: () => peerCloseCount,
        overlayVisible: () => overlayVisible,
        async runTimer() {
            assert.equal(timers.size, 1);
            const [id, callback] = timers.entries().next().value;
            timers.delete(id);
            await callback();
        }
    };
}

test("offer waits for the source profile and keeps it across publisher retries", async () => {
    const profiles = [];
    const harness = makeConnectionHarness({ startPeer: async (isHDR) => profiles.push(isHDR) });
    harness.controller.start();
    const socket = harness.sockets[0];
    await socket.emit("open");
    assert.deepEqual(profiles, []);
    await socket.emit("message", { data: JSON.stringify({ type: "ready", sourceVideoSpec: { isHDR: true } }) });
    await socket.emit("message", { data: JSON.stringify({ type: "codec_pending" }) });
    await harness.runTimer();
    assert.deepEqual(profiles, [true, true]);
    await harness.controller.retry();
    await harness.sockets[1].openAndReady(false);
    assert.deepEqual(profiles, [true, true, false]);
    harness.controller.stop();
});

test("an unsupported profile ends negotiation without retrying a different codec", async () => {
    const harness = makeConnectionHarness();
    harness.controller.start();
    const socket = harness.sockets[0];
    await socket.openAndReady(true);
    await socket.emit("message", { data: JSON.stringify({ type: "error", reason: "supported_video_codec_missing" }) });
    assert.deepEqual(harness.statusUpdates.at(-1), ["overlayCodecRequiredTitle", "overlayCodecAnswerRequiredBody"]);
    assert.equal(socket.readyState, 3);
    assert.equal(harness.timers.size, 0);
});

test("a revoked sharing page stops reconnecting after the socket closes", async () => {
    const harness = makeConnectionHarness({ fetchPage: async () => ({ status: 404 }) });
    harness.controller.start();
    harness.sockets[0].emit("close");
    await harness.runTimer();

    assert.equal(harness.requests.length, 1);
    assert.equal(harness.requests[0].path, "/display/5/capability");
    assert.equal(harness.requests[0].options.cache, "no-store");
    assert.equal(harness.sockets.length, 1);
    assert.equal(harness.timers.size, 0);
    assert.deepEqual(harness.statusUpdates.at(-1), ["overlaySharingStoppedTitle", "overlaySharingStoppedBody"]);
    assert.equal(harness.overlayVisible(), false);
});

test("a live sharing page reconnects after a transient socket loss", async () => {
    const harness = makeConnectionHarness();
    harness.controller.start();
    harness.sockets[0].emit("close");
    await harness.runTimer();

    assert.equal(harness.requests.length, 1);
    assert.equal(harness.sockets.length, 2);
    await harness.sockets[1].openAndReady();
    assert.equal(harness.timers.size, 0);
    assert.deepEqual(harness.statusUpdates.at(-1), ["overlayNegotiatingTitle", "overlayNegotiatingBody"]);
    harness.controller.stop();
});

test("network and server failures keep retrying until the sharing page responds", async () => {
    let attempt = 0;
    const harness = makeConnectionHarness({ fetchPage: async () => {
        attempt += 1;
        if (attempt === 1) throw new TypeError("Network unavailable");
        return { status: attempt === 2 ? 503 : 200 };
    } });
    harness.controller.start();
    harness.sockets[0].emit("close");
    await harness.runTimer();
    assert.equal(harness.sockets.length, 1);
    await harness.runTimer();
    assert.equal(harness.sockets.length, 1);
    await harness.runTimer();
    assert.equal(harness.requests.length, 3);
    assert.equal(harness.sockets.length, 2);
    harness.controller.stop();
});

test("explicit sharing stop is terminal for late peer callbacks", async () => {
    const entered = Promise.withResolvers();
    const start = Promise.withResolvers();
    const harness = makeConnectionHarness({ startPeer: () => {
        entered.resolve();
        return start.promise;
    } });
    harness.controller.start();
    const opening = harness.sockets[0].openAndReady();
    await entered.promise;
    await harness.sockets[0].emit("message", { data: JSON.stringify({ type: "stopped" }) });
    start.reject(new Error("Peer closed"));
    await opening;
    harness.getPeerOptions().onConnectionLost();
    harness.getPeerOptions().transitionConnection("negotiating");

    assert.deepEqual(harness.statusUpdates.at(-1), ["overlaySharingStoppedTitle", "overlaySharingStoppedBody"]);
    assert.equal(harness.timers.size, 0);
    assert.equal(harness.overlayVisible(), false);
    assert.equal(harness.getPeerOptions().getConnectionState(), "closed");
});

test("sharing stop remains visible when an in-flight peer retry completes", async () => {
    let starts = 0;
    let finishRetry;
    const harness = makeConnectionHarness({ startPeer: async () => {
        if (++starts === 1) return;
        await new Promise((resolve) => { finishRetry = resolve; });
    } });
    harness.controller.start();
    await harness.sockets[0].openAndReady();
    await harness.sockets[0].emit("message", { data: JSON.stringify({ type: "codec_pending" }) });
    const retrying = harness.runTimer();
    await harness.sockets[0].emit("message", { data: JSON.stringify({ type: "stopped" }) });
    finishRetry();
    await retrying;
    assert.deepEqual(harness.statusUpdates.at(-1), ["overlaySharingStoppedTitle", "overlaySharingStoppedBody"]);
    assert.equal(harness.overlayVisible(), false);
});

test("an answer completing after sharing stops cannot restore connected status", async () => {
    let finishAnswer;
    const harness = makeConnectionHarness({ applyAnswer: () => new Promise((resolve) => { finishAnswer = resolve; }) });
    harness.controller.start();
    const answering = harness.sockets[0].emit("message", { data: JSON.stringify({ type: "answer", sdp: "answer" }) });
    await harness.sockets[0].emit("message", { data: JSON.stringify({ type: "stopped" }) });
    finishAnswer(true);
    await answering;
    assert.deepEqual(harness.statusUpdates.at(-1), ["overlaySharingStoppedTitle", "overlaySharingStoppedBody"]);
});

test("stopping during a sharing-page check prevents a late reconnection", async () => {
    let finishFetch;
    const harness = makeConnectionHarness({ fetchPage: () => new Promise((resolve) => { finishFetch = resolve; }) });
    harness.controller.start();
    harness.sockets[0].emit("close");
    const checking = harness.runTimer();
    harness.controller.stop();
    assert.equal(typeof finishFetch, "function");
    finishFetch({ status: 200 });
    await checking;

    assert.equal(harness.sockets.length, 1);
    assert.equal(harness.timers.size, 0);
});

test("manual retry clears the pending timer and replaces the existing socket", async () => {
    const harness = makeConnectionHarness();
    harness.controller.start();
    harness.sockets[0].emit("close");
    assert.equal(harness.timers.size, 1);
    await harness.controller.retry();
    assert.equal(harness.timers.size, 0);
    assert.equal(harness.sockets.length, 2);
    harness.sockets[0].emit("close");
    assert.equal(harness.timers.size, 0);
    harness.controller.stop();
});

test("manual retry cannot restart a revoked link", async () => {
    const harness = makeConnectionHarness({ fetchPage: async () => ({ status: 404 }) });
    harness.controller.start();
    await harness.controller.retry();
    await harness.controller.retry();
    assert.equal(harness.requests.length, 1);
    assert.equal(harness.sockets.length, 1);
    assert.equal(harness.timers.size, 0);
});

test("an older reconnect response cannot revoke a manually retried connection", async () => {
    let completeOldRequest;
    let requests = 0;
    const harness = makeConnectionHarness({ fetchPage: () => ++requests === 1
        ? new Promise(resolve => { completeOldRequest = resolve; })
        : Promise.resolve({ status: 200 }) });
    harness.controller.start();
    harness.sockets[0].emit("close");
    const oldReconnect = harness.runTimer();
    await harness.controller.retry();
    completeOldRequest({ status: 404 });
    await oldReconnect;
    assert.equal(harness.sockets.length, 2);
    assert.notEqual(harness.statusUpdates.at(-1)[0], "overlaySharingStoppedTitle");
    harness.controller.stop();
});

for (const pendingOperation of ["initial start", "peer retry", "answer"]) {
    test(`manual retry ignores a late failure from an old ${pendingOperation}`, async () => {
        const entered = Promise.withResolvers();
        const operation = Promise.withResolvers();
        let startCount = 0;
        const pending = () => {
            entered.resolve();
            return operation.promise;
        };
        const harness = makeConnectionHarness({
            startPeer: () => ++startCount === (pendingOperation === "peer retry" ? 2 : 1)
                && pendingOperation !== "answer" ? pending() : Promise.resolve(),
            applyAnswer: pending
        });
        harness.controller.start();
        let oldTask = harness.sockets[0].openAndReady();
        if (pendingOperation !== "initial start") {
            await oldTask;
            if (pendingOperation === "answer") {
                oldTask = harness.sockets[0].emit("message", { data: JSON.stringify({ type: "answer", sdp: "old-answer" }) });
            } else {
                await harness.sockets[0].emit("message", { data: JSON.stringify({ type: "codec_pending" }) });
                oldTask = harness.runTimer();
            }
        }
        await entered.promise;
        await harness.controller.retry();
        const replacement = harness.sockets[1];
        await replacement.openAndReady();
        assert.equal(replacement.readyState, 1);
        operation.reject(new Error("Operation completed after its peer was closed"));
        await oldTask;
        assert.equal(replacement.readyState, 1);
        assert.equal(harness.timers.size, 0);
        assert.equal(harness.getPeerOptions().getConnectionState(), "signalingReady");
        harness.controller.stop();
    });
}

test("media loss disposes the peer before polling the route and negotiating on a new socket", async () => {
    const harness = makeConnectionHarness();
    harness.controller.start();
    const oldSocket = harness.sockets[0];
    await oldSocket.openAndReady();
    harness.getPeerOptions().onConnectionLost("timeout title", "timeout body");
    assert.equal(harness.peerCloseCount(), 1);
    assert.equal(oldSocket.readyState, 3);
    assert.deepEqual(harness.statusUpdates.at(-1), ["timeout title", "timeout body"]);
    await harness.runTimer();
    assert.equal(harness.requests.length, 1);
    assert.equal(harness.sockets.length, 2);
    harness.controller.stop();
});

test("an interrupted answer closes the media session and allows a new negotiation", async () => {
    const harness = makeConnectionHarness({ applyAnswer: async () => { throw new Error("Peer closed"); } });
    harness.controller.start();
    const oldSocket = harness.sockets[0];
    await oldSocket.openAndReady();
    await oldSocket.emit("message", { data: JSON.stringify({ type: "answer", sdp: "answer" }) });
    assert.deepEqual(harness.statusUpdates.at(-1), ["overlayNegotiationFailedTitle", "Peer closed"]);
    assert.equal(oldSocket.readyState, 3);
    await harness.runTimer();
    assert.equal(harness.sockets.length, 2);
    harness.controller.stop();
});
