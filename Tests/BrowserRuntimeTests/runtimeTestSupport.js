"use strict";

const path = require("node:path");

const resourceDirectory = path.resolve(
    __dirname,
    "../../Sources/VoidDisplaySharing/Resources"
);

function loadBrowserRuntimeModules(...resourceNames) {
    // A suite consumes its own namespace, even if another test loaded the
    // same script earlier in this Node process.
    const previous = globalThis.VoidDisplayBrowser;
    globalThis.VoidDisplayBrowser = {};
    try {
        for (const resourceName of resourceNames) {
            const resourcePath = require.resolve(path.join(resourceDirectory, `${resourceName}.js`));
            try {
                require(resourcePath);
            } finally {
                delete require.cache[resourcePath];
            }
        }
        return globalThis.VoidDisplayBrowser;
    } finally {
        if (previous === undefined) delete globalThis.VoidDisplayBrowser;
        else globalThis.VoidDisplayBrowser = previous;
    }
}

module.exports = { loadBrowserRuntimeModules };
