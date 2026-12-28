"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { makeConnectionHarness } = require("./connectionHarness");
const signal = new AbortController().signal;

async function checkReconnectRace(loss, oldResult, newResult, first, stopAfter) {
    const replies = [Promise.withResolvers(), Promise.withResolvers()];
    let requested = 0;
    const harness = makeConnectionHarness({
        fetchPage: () => replies[requested++].promise,
        // No real five-second timers for requests settled explicitly below.
        abortSignal: { timeout: () => signal }
    });
    const { controller, sockets, timers, statusUpdates } = harness;
    controller.start();
    await sockets[0].openAndReady();
    if (loss === "media") harness.getPeerOptions().onConnectionLost();
    else sockets[0].emit("close");
    assert.equal(harness.peerCloseCount(), 1);
    assert.equal(sockets[0].readyState, 3);

    const tasks = [harness.runTimer(), controller.retry()];
    assert.equal(requested, 2);
    let currentSettled = false;
    for (const [step, index] of [first, 1 - first].entries()) {
        if (step === stopAfter) controller.stop();
        const stopped = step >= stopAfter;
        const stale = index === 0 || stopped;
        const updates = statusUpdates.length;
        const closes = harness.peerCloseCount();
        const count = sockets.length;
        const result = index === 0 ? oldResult : newResult;
        if (result === "offline") replies[index].reject(new TypeError("offline"));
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
        assert.equal(timers.size, Number(active && (newResult === 503 || newResult === "offline")));
        assert.equal(statusUpdates.at(-1)[0] === "overlaySharingStoppedTitle", currentSettled && newResult === 404);
    }
    controller.stop();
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
