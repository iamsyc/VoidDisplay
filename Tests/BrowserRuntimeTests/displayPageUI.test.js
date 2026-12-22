"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { loadBrowserRuntimeModules } = require("./runtimeTestSupport");

const { ui } = loadBrowserRuntimeModules("displayPageUI");

test("resolveLocale chooses Simplified Chinese for supported Chinese preferences", () => {
    assert.equal(ui.resolveLocale({ languages: ["fr-FR", "zh-CN"] }), "zhHans");
    assert.equal(ui.resolveLocale({ language: "zh-Hant" }), "zhHans");
});

test("resolveLocale falls back to English", () => {
    assert.equal(ui.resolveLocale({ languages: ["fr-FR", "ja-JP"] }), "en");
    assert.equal(ui.resolveLocale(undefined), "en");
});

test("parseBootstrapJSON accepts only an iceServers array", () => {
    const valid = ui.parseBootstrapJSON('{"iceServers":[{"urls":["stun:localhost"]}]}');
    assert.deepEqual(valid, {
        iceServers: [{ urls: ["stun:localhost"] }]
    });
    assert.deepEqual(ui.parseBootstrapJSON('{"iceServers":"stun:localhost"}'), { iceServers: [] });
    assert.deepEqual(ui.parseBootstrapJSON("not-json"), { iceServers: [] });
    assert.deepEqual(ui.parseBootstrapJSON(""), { iceServers: [] });
});

test("resolveLocale respects the first supported language in the preference order", () => {
    assert.equal(ui.resolveLocale({ languages: ["fr", "en-US", "zh-Hans"] }), "en");
    assert.equal(ui.resolveLocale({ languages: ["zh", "en"] }), "zhHans");
});

function makePage() {
    let now = 0;
    let scheduled = 0;
    let focused = null;
    const timers = new Map();
    const classes = new Set();
    const elements = new Map();
    const listeners = {};
    const documentObject = {
        documentElement: {},
        body: { classList: {
            add: name => classes.add(name),
            remove: name => classes.delete(name),
            toggle: (name, on) => on ? classes.add(name) : classes.delete(name)
        } },
        defaultView: {
            performance: { now: () => now },
            setTimeout(fn, delay) {
                scheduled += 1;
                timers.set(scheduled, { fn, deadline: now + delay });
                return scheduled;
            },
            clearTimeout(id) { timers.delete(id); }
        },
        getElementById(id) {
            if (!elements.has(id)) {
                elements.set(id, {
                    dataset: {}, attributes: {}, writes: 0, text: "", hidden: id === "retry-btn" || id === "hud-info-chip",
                    get textContent() { return this.text; },
                    set textContent(text) { this.text = text; this.writes += 1; },
                    setAttribute(name, value) { this.attributes[name] = value; },
                    addEventListener(name, handler) { this[name] = handler; },
                    querySelector: () => focused,
                    focus() { focused = this; }
                });
            }
            return elements.get(id);
        },
        querySelector: () => documentObject.getElementById("stage"),
        addEventListener(name, handler) { listeners[name] = handler; }
    };
    const control = ui.createDisplayPageUI({
        documentObject, navigatorObject: { language: "zh-CN" }, messagesObject: { en: {}, zhHans: {} }
    });
    return {
        control, listeners, classes, timers, documentObject, element: documentObject.getElementById,
        scheduled: () => scheduled,
        blur() { focused = null; listeners.focusout(); },
        advance(ms) {
            now += ms;
            for (const [id, timer] of timers) {
                if (timer.deadline > now) continue;
                timers.delete(id);
                timer.fn();
            }
        },
        play() {
            control.setConnectionStatus("Live", "Receiving frames");
            control.setLoadingOverlayVisible(false);
            control.setStreamActive(true);
        }
    };
}

test("pointer bursts reuse one hide timer and preserve the full idle delay after the last move", () => {
    const page = makePage();
    page.play();
    page.advance(1800);
    for (let i = 0; i < 1000; i++) page.listeners.pointermove();
    assert.equal(page.scheduled(), 1);
    assert.equal(page.timers.size, 1);
    page.advance(400);
    assert.equal(page.timers.size, 1);
    page.advance(1799);
    assert.equal(page.classes.has("hud-hidden"), false);
    page.advance(1);
    assert.equal(page.classes.has("hud-hidden"), true);
    page.listeners.pointerdown();
    assert.equal(page.classes.has("hud-hidden"), false);
    page.control.setProgressOverlay("Reconnecting", "Retrying");
    assert.equal(page.timers.size, 0);
});

test("details show the latest sample on demand and keyboard focus keeps controls visible", () => {
    const page = makePage();
    page.play();
    const details = page.element("video-details-label");
    const info = page.element("video-info");
    page.control.setVideoInfo("old");
    page.control.setVideoInfo("new");
    assert.equal(info.writes, 0);
    details.click();
    assert.equal(info.textContent, "new");
    assert.equal(details.attributes["aria-expanded"], "true");
    assert.equal(page.timers.size, 0);
    for (let i = 0; i < 1000; i++) page.control.setVideoInfo("new");
    assert.equal(info.writes, 1);
    page.listeners.keydown({ key: "Escape" });
    assert.equal(details.attributes["aria-expanded"], "false");
    assert.equal(page.element("hud-info-chip").hidden, true);
    page.advance(2500);
    assert.equal(page.classes.has("hud-hidden"), false);
    page.blur();
    page.advance(2200);
    assert.equal(page.classes.has("hud-hidden"), true);
});

test("stopping keeps the explanation visible without loading, stale details or unsupported controls", () => {
    const page = makePage();
    assert.equal(page.documentObject.documentElement.lang, "zh-Hans");
    assert.equal(page.element("fullscreen-btn").hidden, true);
    page.play();
    assert.equal(page.element("overlay").hidden, true);
    page.element("video-details-label").click();
    page.control.setStreamActive(false);
    page.control.setConnectionStatus("Stopped", "Request a new link");
    page.control.setLoadingOverlayVisible(false);
    page.advance(5000);
    assert.equal(page.element("stage").dataset.playback, "stopped");
    assert.equal(page.element("overlay").hidden, false);
    assert.equal(page.element("overlay-status-copy").textContent, "Request a new link");
    assert.equal(page.element("hud-info-chip").hidden, true);
    assert.equal(page.timers.size, 0);
    page.control.setConnectionStatus("Stopped");
    assert.equal(page.element("overlay-status-copy").textContent, "");
});
