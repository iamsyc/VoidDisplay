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
            if (
                normalized === "zh-hans" ||
                normalized === "zh-cn" ||
                normalized === "zh-sg" ||
                normalized.startsWith("zh")
            ) {
                return "zhHans";
            }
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
            documentObject.title = t("pageTitle");
            if (retryBtn) retryBtn.textContent = t("retryConnection");
            if (detailsBtn) detailsBtn.textContent = t("streamDetails");
            if (heroEyebrowEl) heroEyebrowEl.textContent = t("heroEyebrow");
        }

        function syncInfoChipVisibility() {
            if (!infoChipEl) return;
            const hasContent = Boolean(
                (videoInfoEl && videoInfoEl.textContent.trim().length > 0) ||
                (connectionStatusDetailEl && !connectionStatusDetailEl.hidden)
            );
            infoChipEl.hidden = !(detailsExpanded && hasContent);
            if (detailsBtn) {
                detailsBtn.setAttribute("aria-expanded", String(detailsExpanded));
            }
        }

        function scheduleHudHide() {
            if (typeof clearTimeout === "function" && hudHideTimer !== null) {
                clearTimeout(hudHideTimer);
                hudHideTimer = null;
            }
            if (!documentObject.body) return;
            documentObject.body.classList.remove("hud-hidden");
            if (isOverlayVisible || detailsExpanded || (retryBtn && !retryBtn.hidden)) {
                return;
            }
            if (typeof setTimeout === "function") {
                hudHideTimer = setTimeout(() => {
                    if (!isOverlayVisible && !detailsExpanded) {
                        documentObject.body.classList.add("hud-hidden");
                    }
                }, 2200);
            }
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
            if (isStreamActive) {
                requestWakeLock();
            } else {
                releaseWakeLock();
            }
        }

        function setVideoInfo(text) {
            if (!videoInfoEl) return;
            videoInfoEl.textContent = String(text || "");
            syncInfoChipVisibility();
        }

        function setConnectionStatus(title, detail = "") {
            if (connectionStatusTitleEl) {
                connectionStatusTitleEl.textContent = title;
            }
            if (connectionStatusDetailEl) {
                connectionStatusDetailEl.textContent = detail;
                connectionStatusDetailEl.hidden = String(detail || "").length === 0;
            }
            if (overlayStatusCopyEl && detail) {
                overlayStatusCopyEl.textContent = detail;
            }
            syncInfoChipVisibility();
        }

        function setLoadingOverlayVisible(visible) {
            isOverlayVisible = Boolean(visible);
            if (overlayEl) {
                overlayEl.hidden = !isOverlayVisible;
            }
            if (isOverlayVisible) {
                releaseWakeLock();
            }
            scheduleHudHide();
        }

        function setProgressOverlay(title, body) {
            setConnectionStatus(title, body);
            setLoadingOverlayVisible(true);
        }

        function applyScaleMode() {
            documentObject.body?.classList.toggle("mode-native", originalScaleEnabled);
            if (scaleModeBtn) {
                scaleModeBtn.textContent = originalScaleEnabled ? t("scaleFit") : t("scaleOriginal");
            }
        }

        function syncFullscreenButtonLabel() {
            if (!fullscreenBtn) return;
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
            detailsExpanded = !detailsExpanded;
            syncInfoChipVisibility();
            scheduleHudHide();
        });
        fullscreenBtn?.addEventListener("click", toggleFullscreen);
        documentObject.addEventListener("fullscreenchange", syncFullscreenButtonLabel);
        documentObject.addEventListener?.("pointermove", scheduleHudHide);
        documentObject.addEventListener?.("touchstart", scheduleHudHide);
        documentObject.addEventListener?.("keydown", scheduleHudHide);
        documentObject.addEventListener?.("visibilitychange", () => {
            if (documentObject.visibilityState === "visible" && isStreamActive) {
                requestWakeLock();
            }
        });

        applyStaticCopy();
        applyScaleMode();
        syncFullscreenButtonLabel();
        syncInfoChipVisibility();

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
