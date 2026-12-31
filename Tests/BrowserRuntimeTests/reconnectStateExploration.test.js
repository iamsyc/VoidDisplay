"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { makeConnectionHarness } = require("./connectionHarness");
const signal = new AbortController().signal;
const offline = new TypeError("offline");

async function checkReconnectRace(loss, oldResult, newResult, first, stopAfter) {
    const replies = [Promise.withResolvers(), Promise.withResolvers()];
    let requested = 0;
    const harness = makeConnectionHarness({
        fetchPage: () => replies[requested++].promise,
        // No real five-second timers for requests settled explicitly below.
        abortSignal: { timeout: () => signal }
    });
    const { controller, sockets, timers, statusUpdates, retry } = harness;
    controller.start();
    await sockets[0].openAndReady();
    if (loss === "media") harness.getPeerOptions().onConnectionLost();
    else sockets[0].emit("close");
    assert.equal(harness.peerCloseCount(), 1);
    assert.equal(sockets[0].readyState, 3);
    assert.equal(retry.available, true);
    assert.equal(retry.delay, 250);

    const tasks = [harness.runTimer(), controller.retry()];
    assert.equal(requested, 2);
    assert.equal(retry.available, false);
    let currentSettled = false;
    for (let step = 0; step < 2; step++) {
        const index = step === 0 ? first : 1 - first;
        if (step === stopAfter) controller.stop();
        const stopped = step >= stopAfter;
        const stale = index === 0 || stopped;
        const updates = statusUpdates.length;
        const closes = harness.peerCloseCount();
        const count = sockets.length;
        const result = index === 0 ? oldResult : newResult;
        if (result === "offline") replies[index].reject(offline);
        else replies[index].resolve({ status: result });
        await tasks[index];

        if (stale) {
            assert.equal(statusUpdates.length, updates);
            assert.equal(harness.peerCloseCount(), closes);
            assert.equal(sockets.length, count);
        } else {
            currentSettled = true;
        }
        const active = currentSettled && !stopped;
        assert.equal(sockets.filter(s => s.readyState !== 3).length, Number(active && newResult === 200));
        const shouldRetry = active && (newResult === 503 || newResult === "offline");
        assert.equal(timers.size, Number(shouldRetry));
        assert.equal(retry.available, shouldRetry);
        if (shouldRetry) assert.equal(retry.delay, 250);
        assert.equal(statusUpdates.at(-1)[0] === "overlaySharingStoppedTitle", currentSettled && newResult === 404);
    }
    controller.stop();
    assert.equal(retry.available, false);
    assert.equal(timers.size, 0);
    assert.ok(sockets.every(s => s.readyState === 3));
}

test("reconnect state exploration rejects stale and stopped responses", async () => {
    const results = [200, 404, 503, "offline"];
    let checked = 0;
    for (const loss of ["socket", "media"]) {
        for (const oldResult of results) for (const newResult of results) {
            for (const first of [0, 1]) for (const stopAfter of [0, 1, 2]) {
                try {
                    await checkReconnectRace(loss, oldResult, newResult, first, stopAfter);
                    checked++;
                } catch (error) {
                    const scenario = { loss, oldResult, newResult, first, stopAfter };
                    error.message = JSON.stringify(scenario) + "\n" + error.message;
                    throw error;
                }
            }
        }
    }
    assert.equal(checked, 192);
});
