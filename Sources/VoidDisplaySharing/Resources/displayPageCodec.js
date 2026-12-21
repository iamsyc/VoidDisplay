(function registerDisplayPageCodec(root) {
    "use strict";

    const namespace = root.VoidDisplayBrowser || {};
    root.VoidDisplayBrowser = namespace;

    function normalizedVideoCodecName(codec) {
        return String(codec?.mimeType || "").toLowerCase();
    }

    function isH265Codec(codec) {
        return normalizedVideoCodecName(codec) === "video/h265";
    }

    function supportsSharedH265Format(codec, isHDR) {
        if (!isH265Codec(codec)) return false;
        const parameters = new Map(String(codec.sdpFmtpLine || "").split(";").map((part) => {
            const [key, value] = part.split("=");
            return [key.trim().toLowerCase(), value?.trim()];
        }));
        // RFC 7798 defaults: Main profile, main tier, Level 3.1, single stream.
        const level = Number(parameters.get("level-id") ?? 93);
        return (parameters.get("profile-space") ?? "0") === "0"
            && (parameters.get("profile-id") ?? "1") === (isHDR ? "2" : "1")
            && (parameters.get("tier-flag") ?? "0") === "0"
            && (parameters.get("tx-mode") ?? "SRST").toUpperCase() === "SRST"
            && Number.isInteger(level) && level >= 180 && level <= 255;
    }

    function isRetransmissionCodec(codec) {
        return normalizedVideoCodecName(codec) === "video/rtx";
    }

    function codecPayloadType(codec) {
        const value = Number(codec?.payloadType ?? codec?.preferredPayloadType ?? NaN);
        return Number.isFinite(value) && value >= 0 ? Math.round(value) : null;
    }

    function rtxAptPayloadType(codec) {
        const parameterApt = Number(codec?.parameters?.apt ?? NaN);
        if (Number.isFinite(parameterApt) && parameterApt >= 0) {
            return Math.round(parameterApt);
        }
        const fmtpLine = String(codec?.sdpFmtpLine || "");
        const match = /(?:^|;)\s*apt=(\d+)\s*(?:;|$)/u.exec(fmtpLine);
        return match ? Number(match[1]) : null;
    }

    function rtxCodecsForPrimaryCodecs(allCodecs, primaryCodecs) {
        const payloadTypes = new Set(primaryCodecs
            .map(codecPayloadType)
            .filter((payloadType) => payloadType !== null));
        if (payloadTypes.size === 0) {
            return [];
        }
        return allCodecs.filter((codec) => {
            if (!isRetransmissionCodec(codec)) return false;
            const apt = rtxAptPayloadType(codec);
            return apt !== null && payloadTypes.has(apt);
        });
    }

    function codecRequirementError(message) {
        const error = new Error(message);
        error.codecRequirement = true;
        return error;
    }

    function isCodecRequirementError(error) {
        return Boolean(error?.codecRequirement);
    }

    function receiverCodecPreferences(receiverConstructor, requiredMessage, isHDR) {
        if (!receiverConstructor || typeof receiverConstructor.getCapabilities !== "function") {
            throw codecRequirementError(requiredMessage);
        }
        const capabilities = receiverConstructor.getCapabilities("video");
        const allCodecs = Array.isArray(capabilities?.codecs) ? capabilities.codecs : [];
        const h265Codecs = allCodecs.filter((codec) => supportsSharedH265Format(codec, isHDR));
        if (h265Codecs.length === 0) {
            throw codecRequirementError(requiredMessage);
        }
        return h265Codecs.concat(rtxCodecsForPrimaryCodecs(allCodecs, h265Codecs));
    }

    function videoCodecsFromSDP(sdp) {
        const lines = String(sdp || "").split(/\r?\n/u);
        let payloadTypes = [];
        let namesByPayloadType = new Map();
        let fmtpByPayloadType = new Map();
        let inVideo = false;
        const codecs = [];

        function flushVideoMedia() {
            if (!inVideo) return;
            for (const payloadType of payloadTypes) {
                const codecName = namesByPayloadType.get(payloadType);
                if (codecName) {
                    codecs.push({ mimeType: `video/${codecName}`, sdpFmtpLine: fmtpByPayloadType.get(payloadType) });
                }
            }
        }

        for (const line of lines) {
            if (line.startsWith("m=")) {
                flushVideoMedia();
                inVideo = line.startsWith("m=video ");
                payloadTypes = [];
                namesByPayloadType = new Map();
                fmtpByPayloadType = new Map();
                if (inVideo) {
                    const parts = line.trim().split(/\s+/u);
                    payloadTypes.push(...parts.slice(3));
                }
                continue;
            }
            if (!inVideo) continue;
            const fmtp = /^a=fmtp:(\d+)\s+(.*)/iu.exec(line);
            if (fmtp) {
                fmtpByPayloadType.set(fmtp[1], fmtp[2]);
                continue;
            }
            const match = /^a=rtpmap:(\d+)\s+([^/\s]+)/iu.exec(line);
            if (match) {
                namesByPayloadType.set(match[1], match[2].toLowerCase());
            }
        }
        flushVideoMedia();

        return codecs;
    }

    function videoCodecNamesFromSDP(sdp) {
        return videoCodecsFromSDP(sdp).map((codec) => normalizedVideoCodecName(codec).slice("video/".length));
    }

    function selectedCodecFromAnswerSDP(sdp, requiredMessage, isHDR) {
        const primaryCodecs = videoCodecsFromSDP(sdp).filter((codec) => !isRetransmissionCodec(codec));
        if (primaryCodecs.length === 0 || primaryCodecs.some((codec) => !supportsSharedH265Format(codec, isHDR))) {
            throw codecRequirementError(requiredMessage);
        }
        return "h265";
    }

    namespace.codec = Object.freeze({
        codecPayloadType,
        codecRequirementError,
        isH265Codec,
        isCodecRequirementError,
        isRetransmissionCodec,
        normalizedVideoCodecName,
        receiverCodecPreferences,
        rtxAptPayloadType,
        rtxCodecsForPrimaryCodecs,
        selectedCodecFromAnswerSDP,
        videoCodecNamesFromSDP
    });
})(globalThis);
