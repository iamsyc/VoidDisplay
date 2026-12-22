(function registerDisplayPageUI(root) {
    "use strict";

    const namespace = root.VoidDisplayBrowser || {};
    root.VoidDisplayBrowser = namespace;

    function resolveLocale(navigatorObject) {
        const preferredLocales = Array.isArray(navigatorObject?.languages) && navigatorObject.languages.length > 0
            ? navigatorObject.languages
            : [navigatorObject?.language || "en"];
        for (const locale of preferredLocales) {
            const normalized = String(locale || "").toLowerCase();
            if (normalized === "en" || normalized.startsWith("en-")) return "en";
            if (normalized === "zh" || normalized.startsWith("zh-")) return "zhHans";
        }
        return "en";
    }

    function parseBootstrapJSON(text) {
        if (!text) {
            return { iceServers: [] };
        }
        try {
            const parsed = JSON.parse(text);
            const iceServers = Array.isArray(parsed?.iceServers) ? parsed.iceServers : [];
            return { iceServers };
        } catch {
            return { iceServers: [] };
        }
    }

    function createDisplayPageUI({ documentObject, navigatorObject, messagesObject }) {
        const videoInfoEl = documentObject.getElementById("video-info");
        const connectionStatusTitleEl = documentObject.getElementById("connection-status-title");
        const connectionStatusDetailEl = documentObject.getElementById("connection-status-detail");
        const overlayEl = documentObject.getElementById("overlay");
        const overlayTitleEl = documentObject.getElementById("overlay-title");
        const hud = documentObject.getElementById("hud");
        const clock = documentObject.defaultView || root;
        const overlayStatusCopyEl = documentObject.getElementById("overlay-status-copy");
        const heroEyebrowEl = documentObject.getElementById("hero-eyebrow");
        const player = documentObject.getElementById("player");
        const stage = documentObject.querySelector(".stage");
        const scaleModeBtn = documentObject.getElementById("scale-mode-btn");
        const detailsBtn = documentObject.getElementById("video-details-label");
        const infoChipEl = documentObject.getElementById("hud-info-chip");
        const fullscreenBtn = documentObject.getElementById("fullscreen-btn");
        const retryBtn = documentObject.getElementById("retry-btn");
        const locale = resolveLocale(navigatorObject);
        const currentMessages = messagesObject[locale] || messagesObject.en;
        let originalScaleEnabled = false;
        let detailsExpanded = false;
        let isOverlayVisible = true;
        let isStreamActive = false;
        let videoInfo = "";
        const hudIdleMs = 2200;
        let hideAt = 0;
        let hudHidden = false;
        let hudHideTimer = null;
        let wakeLockSentinel = null;
        let pendingWakeLock = null;

        function t(key, ...args) {
            const value = currentMessages[key];
            if (typeof value === "function") {
                return value(...args);
            }
            return value ?? messagesObject.en[key] ?? "";
        }

        function applyStaticCopy() {
            if (documentObject.documentElement) documentObject.documentElement.lang = locale === "zhHans" ? "zh-Hans" : "en";
            documentObject.title = t("pageTitle");
            if (retryBtn) retryBtn.textContent = t("retryConnection");
            if (detailsBtn) detailsBtn.textContent = t("streamDetails");
            if (player) player.setAttribute("aria-label", t("pageTitle"));
            if (heroEyebrowEl) heroEyebrowEl.textContent = t("heroEyebrow");
        }

        function setText(element, text) {
            if (element && element.textContent !== text) element.textContent = text;
        }

        function setDetails(expanded) {
            detailsExpanded = expanded;
            if (infoChipEl) infoChipEl.hidden = !expanded;
            if (detailsBtn) detailsBtn.setAttribute("aria-expanded", String(expanded));
            if (expanded) setText(videoInfoEl, videoInfo);
            scheduleHudHide();
        }

        function hideWhenIdle() {
            hudHideTimer = null;
            const remaining = hideAt - clock.performance.now();
            if (remaining > 0) {
                hudHideTimer = clock.setTimeout(hideWhenIdle, Math.ceil(remaining));
                return;
            }
            if (hud?.querySelector(":focus-visible")) return;
            documentObject.body.classList.add("hud-hidden");
            hudHidden = true;
        }

        // A pointer burst only moves the deadline. Keep at most one outstanding timer.
        function scheduleHudHide() {
            if (!documentObject.body) return;
            if (hudHidden) {
                documentObject.body.classList.remove("hud-hidden");
                hudHidden = false;
            }
            if (!isStreamActive || isOverlayVisible || detailsExpanded || documentObject.hidden || (retryBtn && !retryBtn.hidden)) {
                if (hudHideTimer !== null) clock.clearTimeout(hudHideTimer);
                hudHideTimer = null;
                return;
            }
            hideAt = clock.performance.now() + hudIdleMs;
            if (hudHideTimer === null) hudHideTimer = clock.setTimeout(hideWhenIdle, hudIdleMs);
        }

        function syncPlayback() {
            const live = isStreamActive && !isOverlayVisible;
            if (stage) stage.dataset.playback = live ? "live" : isOverlayVisible ? "loading" : "stopped";
            if (overlayEl) overlayEl.hidden = live;
            if (!live && detailsExpanded) setDetails(false);
            else scheduleHudHide();
        }

        async function requestWakeLock() {
            if (!isStreamActive || !navigatorObject?.wakeLock?.request || wakeLockSentinel || pendingWakeLock) return;
            const request = Symbol();
            pendingWakeLock = request;
            try {
                const sentinel = await navigatorObject.wakeLock.request("screen");
                if (pendingWakeLock !== request) {
                    await sentinel.release?.();
                    return;
                }
                wakeLockSentinel = sentinel;
                wakeLockSentinel.addEventListener?.("release", () => {
                    if (wakeLockSentinel === sentinel) {
                        wakeLockSentinel = null;
                    }
                });
            } catch {
                // Wake Lock is optional across browsers/contexts.
            } finally {
                if (pendingWakeLock === request) pendingWakeLock = null;
            }
        }

        function releaseWakeLock() {
            pendingWakeLock = null;
            const sentinel = wakeLockSentinel;
            wakeLockSentinel = null;
            if (sentinel && typeof sentinel.release === "function") {
                Promise.resolve(sentinel.release()).catch(() => {});
            }
        }

        function setStreamActive(active) {
            isStreamActive = Boolean(active);
            syncPlayback();
            if (isStreamActive) {
                requestWakeLock();
            } else {
                releaseWakeLock();
            }
        }

        function setVideoInfo(text) {
            videoInfo = String(text || "");
            if (detailsExpanded) setText(videoInfoEl, videoInfo);
        }

        function setConnectionStatus(title, detail = "") {
            setText(connectionStatusTitleEl, title);
            setText(overlayTitleEl, title);
            setText(overlayStatusCopyEl, detail);
            setText(connectionStatusDetailEl, detail);
            if (connectionStatusDetailEl) connectionStatusDetailEl.hidden = !detail;
        }

        function setLoadingOverlayVisible(visible) {
            isOverlayVisible = Boolean(visible);
            if (isOverlayVisible) releaseWakeLock();
            syncPlayback();
        }

        function setProgressOverlay(title, body) {
            setConnectionStatus(title, body);
            setLoadingOverlayVisible(true);
        }

        function applyScaleMode() {
            documentObject.body?.classList.toggle("mode-native", originalScaleEnabled);
            if (scaleModeBtn) {
                scaleModeBtn.textContent = originalScaleEnabled ? t("scaleFit") : t("scaleOriginal");
                scaleModeBtn.title = originalScaleEnabled ? t("fitToWindow") : t("originalSize");
                scaleModeBtn.setAttribute("aria-label", scaleModeBtn.title);
            }
        }

        function syncFullscreenButtonLabel() {
            if (!fullscreenBtn) return;
            fullscreenBtn.hidden = !documentObject.fullscreenEnabled || !stage?.requestFullscreen;
            fullscreenBtn.textContent = documentObject.fullscreenElement ? t("fullscreenExit") : t("fullscreenEnter");
        }

        async function toggleFullscreen() {
            if (!documentObject.fullscreenEnabled || !stage) return;
            try {
                if (documentObject.fullscreenElement) {
                    await documentObject.exitFullscreen();
                } else {
                    await stage.requestFullscreen();
                }
            } catch {
                // Keep label synced with actual fullscreen state.
            }
        }

        scaleModeBtn?.addEventListener("click", () => {
            originalScaleEnabled = !originalScaleEnabled;
            applyScaleMode();
            scheduleHudHide();
        });
        detailsBtn?.addEventListener("click", () => {
            setDetails(!detailsExpanded);
        });
        fullscreenBtn?.addEventListener("click", toggleFullscreen);
        documentObject.addEventListener("fullscreenchange", () => {
            syncFullscreenButtonLabel();
            scheduleHudHide();
        });
        for (const event of ["pointermove", "pointerdown", "focusin", "focusout"]) {
            documentObject.addEventListener(event, scheduleHudHide);
        }
        documentObject.addEventListener("keydown", (event) => {
            if (event.key === "Escape" && detailsExpanded) {
                setDetails(false);
                detailsBtn.focus();
            } else {
                scheduleHudHide();
            }
        });
        documentObject.addEventListener("visibilitychange", () => {
            scheduleHudHide();
            if (documentObject.visibilityState === "visible" && isStreamActive) {
                requestWakeLock();
            }
        });

        applyStaticCopy();
        applyScaleMode();
        syncFullscreenButtonLabel();
        syncPlayback();

        return Object.freeze({
            player,
            setRetryAvailable(available) {
                if (retryBtn) retryBtn.hidden = !available;
                scheduleHudHide();
            },
            setConnectionStatus,
            setLoadingOverlayVisible,
            setProgressOverlay,
            setStreamActive,
            setVideoInfo,
            t
        });
    }

    namespace.ui = Object.freeze({
        createDisplayPageUI,
        parseBootstrapJSON,
        resolveLocale
    });
})(globalThis);
