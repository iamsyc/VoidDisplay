"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { loadBrowserRuntimeModules } = require("./runtimeTestSupport");

function makeHarness({ includeCodecPreferenceAPI = true, delayedIce = false } = {}) {
    const signals = [];
    const transitions = [];
    const codecPreferences = [{ mimeType: "video/H265", payloadType: 96 }];
    const selectedAnswers = [];
    const monitors = [];
    let peerInstance;
    let videoFrameCallback;
    const connectionLosses = [];

    let offerWaitStarted;
    const offerWait = new Promise((resolve) => { offerWaitStarted = resolve; });
    const offerTimers = new Map();

    class FakePeerConnection extends EventTarget {
        constructor(configuration) {
            super();
            this.configuration = configuration;
            this.connectionState = "new";
            this.localDescription = null;
            this.remoteDescription = null;
            this.codecPreferences = null;
            peerInstance = this;
        }

        addTransceiver(kind, options) {
            this.transceiver = { kind, options };
            if (!includeCodecPreferenceAPI) return {};
            return {
                setCodecPreferences: (preferences) => {
                    this.codecPreferences = preferences;
                }
            };
        }

        async createOffer() {
            return {
                type: "offer",
                sdp: "v=0\r\na=ice-ufrag:test\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n"
            };
        }

        async setLocalDescription(description) {
            this.localDescription = delayedIce ? { ...description, sdp: "v=0\r\n" } : description;
        }

        async setRemoteDescription(description) {
            this.remoteDescription = description;
        }

        async addIceCandidate(candidate) {
            this.lastIceCandidate = candidate;
        }

        close() {
            this.closed = true;
        }
    }

    const player = {
        readyState: 0,
        srcObject: null,
        addEventListener() {},
        removeEventListener() {},
        requestVideoFrameCallback(callback) {
            videoFrameCallback = callback;
            return 1;
        },
        cancelVideoFrameCallback(id) {
            assert.equal(id, 1);
            videoFrameCallback = null;
        }
    };
    const ui = {
        player,
        setConnectionStatus() {},
        setLoadingOverlayVisible() {},
        setVideoInfo() {},
        t: (key) => key
    };
    const codec = {
        codecRequirementError: (message) => Object.assign(new Error(message), { codecRequirement: true }),
        receiverCodecPreferences: () => codecPreferences,
        selectedCodecFromAnswerSDP: (sdp) => {
            selectedAnswers.push(sdp);
            return "h265";
        }
    };
    const statsAPI = {
        createBrowserStatsMonitor: () => {
            const monitor = {
                startedWith: null,
                stopped: false,
                starts: 0,
                start(activePeer) {
                    this.startedWith = activePeer;
                    this.starts += 1;
                    this.stopped = false;
                },
                stop() { this.stopped = true; }
            };
            monitors.push(monitor);
            return monitor;
        },
        sourceSpecFromSignal: (value) => value ?? null
    };
    const windowObject = {
        RTCPeerConnection: FakePeerConnection,
        RTCRtpReceiver: {},
        performance: { now: () => 0 },
        setTimeout: delayedIce ? (callback, duration) => {
            assert.equal(duration, 2000);
            const id = Symbol("offer deadline");
            offerTimers.set(id, callback);
            offerWaitStarted();
            return id;
        } : setTimeout,
        clearTimeout: delayedIce ? (id) => offerTimers.delete(id) : clearTimeout
    };
    const { peer } = loadBrowserRuntimeModules("displayPagePeer");
    let streamingStartedCount = 0;
    const controller = peer.createDisplayPagePeer({
        windowObject,
        bootstrap: { iceServers: [{ urls: ["stun:localhost"] }] },
        ui,
        codec,
        statsAPI,
        getConnectionState: () => "negotiating",
        transitionConnection: (state) => transitions.push(state),
        sendSignal: async (signal) => { signals.push(signal); },
        onStreamingStarted: () => { streamingStartedCount += 1; },
        onConnectionLost: (...args) => connectionLosses.push(args)
    });

    return {
        windowObject,
        connectionLosses,
        codecPreferences,
        controller,
        getPeer: () => peerInstance,
        getStreamingStartedCount: () => streamingStartedCount,
        getVideoFrameCallback: () => videoFrameCallback,
        monitors,
        offerTimers,
        offerWait,
        player,
        selectedAnswers,
        signals,
        transitions
    };
}

test("peer start applies H265 preferences and sends an ICE-complete offer", async () => {
    const harness = makeHarness();

    await harness.controller.start();

    const activePeer = harness.getPeer();
    assert.deepEqual(activePeer.configuration, {
        iceServers: [{ urls: ["stun:localhost"] }]
    });
    assert.deepEqual(activePeer.codecPreferences, harness.codecPreferences);
    assert.equal(harness.signals.length, 1);
    assert.equal(harness.signals[0].type, "offer");
    assert.match(harness.signals[0].sdp, /a=ice-ufrag:test/u);
    assert.deepEqual(harness.transitions, ["negotiating"]);
});

test("delayed ICE credentials wake the offer on a browser event without advancing the deadline", async () => {
    const harness = makeHarness({ delayedIce: true });
    const startup = harness.controller.start();
    await harness.offerWait;

    const activePeer = harness.getPeer();
    assert.equal(harness.signals.length, 0);
    assert.equal(harness.offerTimers.size, 1);
    activePeer.localDescription = await activePeer.createOffer();
    activePeer.dispatchEvent(new Event("icegatheringstatechange"));
    await startup;

    assert.equal(harness.signals[0].type, "offer");
    assert.equal(harness.offerTimers.size, 0);
});

test("closing a peer cancels its pending offer and ignores subsequent events", async () => {
    const harness = makeHarness({ delayedIce: true });
    const startup = harness.controller.start();
    await harness.offerWait;

    const activePeer = harness.getPeer();
    harness.controller.close();
    activePeer.localDescription = await activePeer.createOffer();
    activePeer.dispatchEvent(new Event("signalingstatechange"));
    await startup;

    assert.equal(harness.signals.length, 0);
    assert.equal(harness.offerTimers.size, 0);
});

test("the one-shot offer deadline rejects when ICE credentials are still missing", async () => {
    const harness = makeHarness({ delayedIce: true });
    const startup = harness.controller.start();
    await harness.offerWait;
    const rejection = assert.rejects(startup, /missing ICE credentials/u);

    const [expire] = harness.offerTimers.values();
    expire();
    await rejection;

    assert.equal(harness.signals.length, 0);
    assert.equal(harness.offerTimers.size, 0);
});

test("peer start rejects browsers without codec preference support", async () => {
    const harness = makeHarness({ includeCodecPreferenceAPI: false });

    await assert.rejects(
        harness.controller.start(),
        (error) => error.codecRequirement === true
    );
});

test("a profile change in the answer cannot turn an HDR negotiation into SDR", async () => {
    const harness = makeHarness();
    await harness.controller.start(true);
    await assert.rejects(
        harness.controller.applyAnswer({ sdp: "answer", sourceVideoSpec: { isHDR: false } }, true),
        (error) => error.codecRequirement === true
    );
    assert.equal(harness.getPeer().remoteDescription, null);
});

test("applyAnswer validates H265 and installs the remote description", async () => {
    const harness = makeHarness();
    await harness.controller.start(false);
    const answerSDP = "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=rtpmap:96 H265/90000\r\n";

    const applied = await harness.controller.applyAnswer({
        sdp: answerSDP,
        sourceVideoSpec: { width: 1920, height: 1080, framesPerSecond: 60, isHDR: false }
    }, false);

    assert.equal(applied, true);
    assert.deepEqual(harness.selectedAnswers, [answerSDP]);
    assert.deepEqual(harness.getPeer().remoteDescription, {
        type: "answer",
        sdp: answerSDP
    });
});

test("close prevents an old track callback from entering streaming state", async () => {
    const harness = makeHarness();
    await harness.controller.start();
    const activePeer = harness.getPeer();
    const trackHandler = activePeer.ontrack;
    const stream = { id: "stream-1" };

    trackHandler({ streams: [stream] });
    const oldCallback = harness.getVideoFrameCallback();
    harness.controller.close();
    assert.equal(harness.getVideoFrameCallback(), null);
    harness.player.readyState = 2;
    oldCallback();

    assert.equal(activePeer.closed, true);
    assert.equal(harness.player.srcObject, null);
    assert.equal(harness.getStreamingStartedCount(), 0);
    assert.deepEqual(harness.transitions, ["negotiating"]);
    assert.equal(harness.monitors[0].startedWith, null);
});

test("a replaced peer cannot send an offer after its pending description completes", async () => {
    const harness = makeHarness();
    let finishDescription;
    let descriptionStarted;
    const entered = new Promise(resolve => { descriptionStarted = resolve; });
    const oldStart = harness.controller.start();
    const oldPeer = harness.getPeer();
    oldPeer.setLocalDescription = async description => {
        descriptionStarted();
        await new Promise(resolve => { finishDescription = resolve; });
        oldPeer.localDescription = description;
    };
    await entered;
    await harness.controller.start();
    assert.equal(harness.signals.length, 1);
    finishDescription();
    await oldStart;
    assert.equal(harness.signals.length, 1);
    assert.deepEqual(harness.transitions, ["negotiating"]);
    assert.equal(harness.getPeer().closed, undefined);
    harness.controller.close();
});

test("a replaced track timeout cannot close the current peer", async () => {
    const harness = makeHarness();
    await harness.controller.start();
    let fireTimeout;
    harness.windowObject.setTimeout = callback => { fireTimeout = callback; return 1; };
    harness.windowObject.clearTimeout = () => {};
    harness.getPeer().ontrack({ streams: [{ id: "old-stream" }] });
    await harness.controller.start();
    const replacement = harness.getPeer();
    fireTimeout();
    assert.equal(replacement.closed, undefined);
    assert.deepEqual(harness.transitions, ["negotiating", "negotiating"]);
    harness.controller.close();
});

test("first-frame timeout releases the callback and requests a fresh signaling connection", async () => {
    const harness = makeHarness();
    await harness.controller.start();
    let timeout;
    harness.windowObject.setTimeout = callback => { timeout = callback; return 1; };
    harness.windowObject.clearTimeout = () => {};
    harness.getPeer().ontrack({ streams: [{ id: "stream" }] });
    timeout();
    assert.deepEqual(harness.connectionLosses, [["overlayFirstFrameTimeoutTitle", "overlayFirstFrameTimeoutBody"]]);
    assert.equal(harness.getVideoFrameCallback(), null);
    harness.controller.close();
});

test("only a fresh frame starts streaming and sampling after a track change on a live peer", async () => {
    const h = makeHarness();
    const timers = new Set();
    h.windowObject.setTimeout = callback => { timers.add(callback); return callback; };
    h.windowObject.clearTimeout = callback => timers.delete(callback);
    await h.controller.start();
    const peer = h.getPeer();
    const [monitor] = h.monitors;
    peer.ontrack({ streams: [{ id: "first" }] });
    const staleFrame = h.getVideoFrameCallback();
    const [staleDeadline] = timers;
    h.player.readyState = 2;
    peer.ontrack({ streams: [{ id: "current" }] });
    staleFrame();
    staleDeadline();
    assert.equal(h.player.srcObject.id, "current");
    assert.equal(timers.size, 1);
    assert.deepEqual(h.connectionLosses, []);
    assert.equal(h.getStreamingStartedCount(), 0);
    assert.equal(monitor.starts, 0);
    const liveFrame = h.getVideoFrameCallback();
    liveFrame();
    assert.equal(timers.size, 0);
    assert.deepEqual(h.transitions, ["negotiating", "streaming"]);
    assert.equal(monitor.startedWith, peer);
    assert.equal(monitor.starts, 1);
    assert.equal(monitor.stopped, false);
    peer.ontrack({ streams: [{ id: "next" }] });
    assert.equal(monitor.stopped, true);
    liveFrame();
    assert.equal(monitor.starts, 1);
    h.getVideoFrameCallback()();
    assert.equal(h.getStreamingStartedCount(), 2);
    assert.equal(monitor.starts, 2);
    h.controller.close();
    assert.equal(monitor.stopped, true);
    assert.equal(timers.size, 0);
    assert.equal(h.getVideoFrameCallback(), null);
    assert.equal(h.player.srcObject, null);
});
