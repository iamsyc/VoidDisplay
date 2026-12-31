"use strict";

const assert = require("node:assert/strict");
const { loadBrowserRuntimeModules } = require("./runtimeTestSupport");

const { connection } = loadBrowserRuntimeModules("displayPageConnection");

class FakeSocket {
    static CONNECTING = 0;
    static OPEN = 1;
    constructor(sockets, url) {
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

function makeConnectionHarness({
    abortSignal = AbortSignal,
    fetchPage = async () => ({ status: 200 }),
    startPeer = async () => {},
    applyAnswer = async () => true
} = {}) {
    const sockets = [];
    const timers = new Map();
    const retry = { available: false, delay: null };
    const requests = [];
    const statusUpdates = [];
    let nextTimerID = 1;
    let peerOptions;
    let peerCloseCount = 0;
    let overlayVisible = false;
    const controller = connection.createDisplayPageConnection({
        windowObject: {
            // Reuse the methods, but give every session a private socket list.
            WebSocket: Object.assign(FakeSocket.bind(null, sockets), {
                CONNECTING: FakeSocket.CONNECTING,
                OPEN: FakeSocket.OPEN
            }),
            RTCPeerConnection() {},
            AbortSignal: abortSignal,
            location: { protocol: "http:", host: "localhost:8089", pathname: "/display/5/capability" },
            addEventListener() {},
            setTimeout(callback, delay) {
                retry.delay = delay;
                const id = nextTimerID++;
                timers.set(id, callback);
                return id;
            },
            clearTimeout(id) { timers.delete(id); },
            fetch(path, options) { requests.push({ path, options }); return fetchPage(); }
        },
        signalPath: "/signal/5/capability",
        bootstrap: { iceServers: [] },
        ui: {
            t: (key) => key,
            setRetryAvailable(available) { retry.available = available; },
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
        controller, sockets, timers, requests, statusUpdates, retry,
        getPeerOptions: () => peerOptions,
        peerCloseCount: () => peerCloseCount,
        overlayVisible: () => overlayVisible,
        runTimer() {
            assert.equal(timers.size, 1);
            const [id, callback] = timers.entries().next().value;
            timers.delete(id);
            return callback();
        }
    };
}

module.exports = { connection, makeConnectionHarness };
