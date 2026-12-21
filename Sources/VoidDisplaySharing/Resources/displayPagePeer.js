(function registerDisplayPagePeer(root) {
    "use strict";

    const namespace = root.VoidDisplayBrowser || {};
    root.VoidDisplayBrowser = namespace;

    function createDisplayPagePeer({
        windowObject,
        bootstrap,
        ui,
        codec,
        statsAPI,
        getConnectionState,
        transitionConnection,
        sendSignal,
        onStreamingStarted,
        onConnectionLost
    }) {
        const firstVideoFrameTimeoutMs = 10000;
        const localOfferIceTimeoutMs = 2000;
        let peer = null;
        let cancelFirstFrameWait = null;
        let cancelLocalOfferWait = null;
        let expectedSourceVideoSpec = null;

        const browserStatsMonitor = statsAPI.createBrowserStatsMonitor({
            windowObject,
            performanceObject: windowObject.performance,
            player: ui.player,
            getPeer: () => peer,
            getSourceSpec: () => expectedSourceVideoSpec,
            getState: getConnectionState,
            setVideoInfo: ui.setVideoInfo,
            t: ui.t
        });

        function close() {
            cancelLocalOfferWait?.();
            cancelFirstFrameWait?.();
            browserStatsMonitor.stop();
            if (peer) {
                peer.ontrack = null;
                peer.onicecandidate = null;
                peer.onconnectionstatechange = null;
                peer.close();
                peer = null;
            }
            expectedSourceVideoSpec = null;
            ui.player.srcObject = null;
            ui.setVideoInfo("");
        }

        function localOfferSDPWithIceCredentials(activePeer) {
            const localDescription = activePeer.localDescription;
            if (
                !localDescription ||
                localDescription.type !== "offer" ||
                typeof localDescription.sdp !== "string" ||
                localDescription.sdp.length === 0
            ) {
                return null;
            }
            if (!/(^|\r?\n)a=ice-ufrag:/u.test(localDescription.sdp)) {
                return null;
            }
            return localDescription.sdp;
        }

        function waitForLocalOfferSDP(activePeer) {
            const initialSDP = localOfferSDPWithIceCredentials(activePeer);
            if (initialSDP) return Promise.resolve(initialSDP);

            return new Promise((resolve, reject) => {
                const events = ["icecandidate", "icegatheringstatechange", "signalingstatechange"];
                function cleanup() {
                    for (const event of events) activePeer.removeEventListener(event, checkDescription);
                    windowObject.clearTimeout(timeoutID);
                    cancelLocalOfferWait = null;
                }
                function checkDescription() {
                    const sdp = localOfferSDPWithIceCredentials(activePeer);
                    if (!sdp) return;
                    cleanup();
                    resolve(sdp);
                }
                const timeoutID = windowObject.setTimeout(() => {
                    // Recheck once at the deadline in case the browser omitted a notification.
                    const sdp = localOfferSDPWithIceCredentials(activePeer);
                    cleanup();
                    if (sdp) resolve(sdp);
                    else reject(new Error("Local WebRTC offer is missing ICE credentials."));
                }, localOfferIceTimeoutMs);
                cancelLocalOfferWait = () => {
                    cleanup();
                    resolve(null);
                };
                for (const event of events) activePeer.addEventListener(event, checkDescription);
            });
        }

        function waitForFirstVideoFrame(activePeer, stream, isHDR) {
            cancelFirstFrameWait?.();
            const player = ui.player;
            if (player.srcObject) {
                browserStatsMonitor.stop();
                ui.setVideoInfo("");
            }
            let timeoutID = null;
            let frameID = null;
            function cleanup() {
                windowObject.clearTimeout(timeoutID);
                if (frameID !== null) player.cancelVideoFrameCallback(frameID);
                player.removeEventListener("loadeddata", checkReadyState);
                player.removeEventListener("canplay", checkReadyState);
                player.removeEventListener("playing", checkReadyState);
                cancelFirstFrameWait = null;
            }
            function didReceiveFrame() {
                if (cancelFirstFrameWait !== cleanup) return;
                cleanup();
                ui.setConnectionStatus(ui.t("statusLive"), ui.t("overlayLiveBody"));
                ui.setLoadingOverlayVisible(false);
                onStreamingStarted();
                transitionConnection("streaming");
                browserStatsMonitor.start(activePeer);
            }
            function checkReadyState() {
                if (Number(player.readyState) >= 2) didReceiveFrame();
            }
            cancelFirstFrameWait = cleanup;
            player.srcObject = stream;
            timeoutID = windowObject.setTimeout(() => {
                if (cancelFirstFrameWait !== cleanup) return;
                cleanup();
                onConnectionLost(ui.t("overlayFirstFrameTimeoutTitle"), ui.t("overlayFirstFrameTimeoutBody", isHDR));
            }, firstVideoFrameTimeoutMs);
            if (typeof player.requestVideoFrameCallback === "function") {
                frameID = player.requestVideoFrameCallback(didReceiveFrame);
            } else {
                player.addEventListener("loadeddata", checkReadyState);
                player.addEventListener("canplay", checkReadyState);
                player.addEventListener("playing", checkReadyState);
                checkReadyState();
            }
        }

        async function start(isHDR) {
            close();
            const requiredMessage = ui.t("overlayCodecRequiredBody", isHDR);
            peer = new windowObject.RTCPeerConnection({ iceServers: bootstrap.iceServers ?? [] });
            const activePeer = peer;
            if (typeof activePeer.addTransceiver !== "function") {
                throw codec.codecRequirementError(requiredMessage);
            }
            const codecPreferences = codec.receiverCodecPreferences(
                windowObject.RTCRtpReceiver,
                requiredMessage,
                isHDR
            );
            const transceiver = activePeer.addTransceiver("video", { direction: "recvonly" });
            if (typeof transceiver.setCodecPreferences !== "function") {
                throw codec.codecRequirementError(requiredMessage);
            }
            try {
                transceiver.setCodecPreferences(codecPreferences);
            } catch {
                throw codec.codecRequirementError(requiredMessage);
            }

            activePeer.ontrack = (event) => {
                const stream = event.streams?.[0];
                if (peer === activePeer && stream) waitForFirstVideoFrame(activePeer, stream, isHDR);
            };

            activePeer.onicecandidate = (event) => {
                if (!event.candidate) {
                    sendSignal({ type: "ice_complete" });
                    return;
                }
                sendSignal({
                    type: "ice_candidate",
                    candidate: event.candidate.candidate,
                    sdpMid: event.candidate.sdpMid,
                    sdpMLineIndex: event.candidate.sdpMLineIndex
                });
            };

            activePeer.onconnectionstatechange = () => {
                if (
                    activePeer.connectionState === "failed" ||
                    activePeer.connectionState === "disconnected"
                ) {
                    onConnectionLost();
                }
            };

            const offer = await activePeer.createOffer();
            if (peer !== activePeer) return;
            await activePeer.setLocalDescription(offer);
            if (peer !== activePeer) return;
            const sdp = await waitForLocalOfferSDP(activePeer);
            if (!sdp || peer !== activePeer) return;
            await sendSignal({ type: "offer", sdp });
            if (peer !== activePeer) return;
            transitionConnection("negotiating");
        }

        async function applyAnswer(payload, isHDR) {
            if (!peer || typeof payload.sdp !== "string") return false;
            const requiredMessage = ui.t("overlayCodecAnswerRequiredBody", isHDR);
            if (payload.sourceVideoSpec.isHDR !== isHDR) {
                throw codec.codecRequirementError(requiredMessage);
            }
            codec.selectedCodecFromAnswerSDP(payload.sdp, requiredMessage, isHDR);
            expectedSourceVideoSpec = statsAPI.sourceSpecFromSignal(payload.sourceVideoSpec);
            await peer.setRemoteDescription({
                type: "answer",
                sdp: payload.sdp
            });
            return true;
        }

        async function addIceCandidate(payload) {
            if (!peer || typeof payload.candidate !== "string") return false;
            await peer.addIceCandidate({
                candidate: payload.candidate,
                sdpMid: payload.sdpMid || null,
                sdpMLineIndex: Number.isInteger(payload.sdpMLineIndex) ? payload.sdpMLineIndex : 0
            });
            return true;
        }

        return Object.freeze({
            addIceCandidate,
            applyAnswer,
            close,
            start
        });
    }

    namespace.peer = Object.freeze({ createDisplayPagePeer });
})(globalThis);
