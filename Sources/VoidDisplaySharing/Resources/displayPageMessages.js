const messages = {
    en: {
        retryConnection: "Retry now",
        streamDetails: "Stream details",
        pageTitle: "Screen Share",
        heroEyebrow: "VoidDisplay",
        statusSignalingConnected: "Signaling connected",
        statusConnected: "Connected",
        statusLive: "Live",
        statusStopped: "Stopped",
        statusConnectionError: "Connection error",
        statusLiveWithStats: (codec, width, height, fps) => `${codec} · ${width}×${height} ${fps} fps`,
        statusLiveWithSource: (codec, width, height, fps, sourceWidth, sourceHeight, sourceFps) =>
            `${codec} · ${width}×${height} ${fps} fps\nSource · ${sourceWidth}×${sourceHeight} ${sourceFps} fps`,
        statusLiveLowMotionWithSource: (codec, width, height, sourceWidth, sourceHeight, sourceFps) =>
            `${codec} · ${width}×${height}\nSource · ${sourceWidth}×${sourceHeight} ${sourceFps} fps, low-motion screen updates on change`,
        statusLiveBelowSource: (codec, width, height, fps, sourceWidth, sourceHeight, sourceFps) =>
            `${codec} · ${width}×${height} ${fps} fps\nSource · ${sourceWidth}×${sourceHeight} ${sourceFps} fps`,
        scaleFit: "Fit",
        originalSize: "Show at original size (1:1)",
        fitToWindow: "Fit to window",
        scaleOriginal: "1:1",
        fullscreenEnter: "Fullscreen",
        fullscreenExit: "Exit Fullscreen",
        overlayConnectingTitle: "Connecting…",
        overlayConnectingBody: "Connecting to the Mac sharing this display.",
        overlayNegotiatingTitle: "Negotiating…",
        overlayNegotiatingBody: "Preparing the video stream.",
        overlayLiveBody: "Connected and receiving frames.",
        overlayReconnectTitle: "Reconnecting…",
        overlayReconnectBody: "Connection interrupted. We’ll try again automatically.",
        overlayConnectionLostTitle: "Connection lost",
        overlayConnectionLostBody: "Trying to reconnect to the stream.",
        overlayWebSocketRequiredTitle: "WebSocket required",
        overlayWebSocketRequiredBody: "Open this link in a browser that supports WebSockets.",
        overlayWebRTCRequiredTitle: "WebRTC required",
        overlayWebRTCRequiredBody: "Open this link in a browser that supports WebRTC.",
        overlayCodecRequiredTitle: (isHDR) => isHDR ? "HDR requires H.265 Main 10" : "H.265 required",
        overlayCodecRequiredBody: (isHDR) => isHDR
            ? "This browser or device cannot receive H.265 Main 10 Level 6 over WebRTC. Try a compatible device or ask the host to share in SDR."
            : "This browser or device does not provide the H.265 Main Level 6 playback capability required for sharing.",
        overlayCodecAnswerRequiredBody: (isHDR) => isHDR
            ? "The connection did not negotiate H.265 Main 10 Level 6 for this HDR stream. Ask the host to share in SDR."
            : "The connection did not negotiate the H.265 Main Level 6 video required for sharing.",
        overlayFirstFrameTimeoutTitle: "Waiting for video",
        overlayFirstFrameTimeoutBody: (isHDR) => isHDR
            ? "No HDR frame received yet. Retrying automatically. If this continues, check that your device supports H.265 Main 10."
            : "Timed out waiting for the first video frame. Retrying automatically.",
        overlayCodecPendingTitle: "Preparing video codec",
        overlayCodecPendingBody: "The source stream is still preparing H.265. Retrying automatically.",
        overlayNegotiationFailedTitle: "Negotiation failed",
        overlayNegotiationFailedFallback: "Failed to create WebRTC offer.",
        overlaySharingStoppedTitle: "Sharing stopped",
        overlaySharingStoppedBody: "This sharing session has ended. Ask the host for a new access link.",
        overlayStreamErrorTitle: "Stream error",
        overlayStreamErrorFallback: "Unknown signaling error.",
        footnote: "Use `1:1` for original size and `Fullscreen` for immersive view."
    },
    zhHans: {
        retryConnection: "立即重试",
        streamDetails: "画面详情",
        pageTitle: "屏幕共享",
        heroEyebrow: "VoidDisplay",
        statusSignalingConnected: "信令已连接",
        statusConnected: "已连接",
        statusLive: "正在共享",
        statusStopped: "已停止",
        statusConnectionError: "连接出错",
        statusLiveWithStats: (codec, width, height, fps) => `${codec} · ${width}×${height} ${fps} fps`,
        statusLiveWithSource: (codec, width, height, fps, sourceWidth, sourceHeight, sourceFps) =>
            `${codec} · ${width}×${height} ${fps} fps\n源画面 · ${sourceWidth}×${sourceHeight} ${sourceFps} fps`,
        statusLiveLowMotionWithSource: (codec, width, height, sourceWidth, sourceHeight, sourceFps) =>
            `${codec} · ${width}×${height}\n源画面 · ${sourceWidth}×${sourceHeight} ${sourceFps} fps，静态画面按变化更新`,
        statusLiveBelowSource: (codec, width, height, fps, sourceWidth, sourceHeight, sourceFps) =>
            `${codec} · ${width}×${height} ${fps} fps\n源画面 · ${sourceWidth}×${sourceHeight} ${sourceFps} fps`,
        scaleFit: "适应",
        originalSize: "按原始尺寸显示 (1:1)",
        fitToWindow: "适应窗口",
        scaleOriginal: "1:1",
        fullscreenEnter: "全屏",
        fullscreenExit: "退出全屏",
        overlayConnectingTitle: "连接中…",
        overlayConnectingBody: "正在连接共享屏幕的 Mac。",
        overlayNegotiatingTitle: "协商中…",
        overlayNegotiatingBody: "正在准备接收画面。",
        overlayLiveBody: "已连接并开始接收画面。",
        overlayReconnectTitle: "正在重连…",
        overlayReconnectBody: "连接已中断，正在自动重试。",
        overlayConnectionLostTitle: "连接已断开",
        overlayConnectionLostBody: "正在尝试重新连接画面流。",
        overlayWebSocketRequiredTitle: "需要 WebSocket",
        overlayWebSocketRequiredBody: "请使用支持 WebSocket 的浏览器打开此链接。",
        overlayWebRTCRequiredTitle: "需要 WebRTC",
        overlayWebRTCRequiredBody: "请使用支持 WebRTC 的浏览器打开此链接。",
        overlayCodecRequiredTitle: (isHDR) => isHDR ? "HDR 需要 H.265 Main 10" : "需要 H.265",
        overlayCodecRequiredBody: (isHDR) => isHDR
            ? "当前浏览器或设备不支持通过 WebRTC 接收 H.265 Main 10 Level 6 视频。请换用支持的设备，或请共享者改用 SDR。"
            : "当前浏览器或设备未提供共享所需的 H.265 Main Level 6 播放能力。",
        overlayCodecAnswerRequiredBody: (isHDR) => isHDR
            ? "连接未协商到 HDR 共享所需的 H.265 Main 10 Level 6 视频。请联系共享者改用 SDR。"
            : "连接未协商到共享所需的 H.265 Main Level 6 视频。",
        overlayFirstFrameTimeoutTitle: "正在等待画面",
        overlayFirstFrameTimeoutBody: (isHDR) => isHDR
            ? "等待 HDR 首帧超时，正在自动重试。若一直没有画面，请确认设备支持 H.265 Main 10。"
            : "等待首帧超时，正在自动重试。",
        overlayCodecPendingTitle: "正在准备视频编码",
        overlayCodecPendingBody: "源端仍在准备 H.265，正在自动重试。",
        overlayNegotiationFailedTitle: "协商失败",
        overlayNegotiationFailedFallback: "创建 WebRTC offer 失败。",
        overlaySharingStoppedTitle: "共享已停止",
        overlaySharingStoppedBody: "本次共享已结束，请向共享者获取新的访问链接。",
        overlayStreamErrorTitle: "画面错误",
        overlayStreamErrorFallback: "发生未知信令错误。",
        footnote: "使用“1:1”查看原始尺寸，使用“全屏”进入沉浸式观看。"
    }
};
