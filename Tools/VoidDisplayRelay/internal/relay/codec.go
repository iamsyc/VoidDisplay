package relay

import (
	"errors"
	"strconv"
	"strings"

	pionsdp "github.com/pion/sdp/v3"
	"github.com/pion/webrtc/v4"
)

type videoCodec string

const (
	videoCodecH265       videoCodec = "h265"
	videoCodecH265Main10 videoCodec = "h265-main10"
	playoutDelayURI                 = "http://www.webrtc.org/experiments/rtp-hdrext/playout-delay"
)

var errSupportedVideoCodecMissing = errors.New("supported_video_codec_missing")
var errUnsupportedVideoCodecOffered = errors.New("unsupported_video_codec_offered")
var errPublisherCodecPending = errors.New("publisher_codec_pending")
var errPublisherCodecDuplicate = errors.New("publisher_video_codec_duplicate")

var h265RTCPFeedback = []webrtc.RTCPFeedback{
	{Type: "goog-remb"},
	{Type: "ccm", Parameter: "fir"},
	{Type: "nack"},
	{Type: "nack", Parameter: "pli"},
}

// Each publisher carries one HEVC profile at Level 6. Give each profile its
// own RTP and RTX payload types so Pion can advertise them independently.
var h265CodecParameters = map[videoCodec][]webrtc.RTPCodecParameters{
	videoCodecH265:       hevcParameters("1", 45),
	videoCodecH265Main10: hevcParameters("2", 47),
}

func hevcParameters(profile string, payloadType webrtc.PayloadType) []webrtc.RTPCodecParameters {
	return []webrtc.RTPCodecParameters{
		{
			RTPCodecCapability: webrtc.RTPCodecCapability{
				MimeType:     webrtc.MimeTypeH265,
				ClockRate:    90000,
				SDPFmtpLine:  "level-id=180;profile-id=" + profile + ";tier-flag=0;tx-mode=SRST",
				RTCPFeedback: h265RTCPFeedback,
			},
			PayloadType: payloadType,
		},
		{
			RTPCodecCapability: webrtc.RTPCodecCapability{
				MimeType:    webrtc.MimeTypeRTX,
				ClockRate:   90000,
				SDPFmtpLine: "apt=" + strconv.Itoa(int(payloadType)),
			},
			PayloadType: payloadType + 1,
		},
	}
}

func registerVideoCodecs(mediaEngine *webrtc.MediaEngine) error {
	for _, profile := range []videoCodec{videoCodecH265, videoCodecH265Main10} {
		for _, codec := range h265CodecParameters[profile] {
			if err := mediaEngine.RegisterCodec(codec, webrtc.RTPCodecTypeVideo); err != nil {
				return err
			}
		}
	}
	return mediaEngine.RegisterHeaderExtension(
		webrtc.RTPHeaderExtensionCapability{URI: playoutDelayURI},
		webrtc.RTPCodecTypeVideo,
		webrtc.RTPTransceiverDirectionSendonly,
	)
}

func hevcCodec(name, fmtp string, viewer bool) videoCodec {
	if !strings.EqualFold(name, "H265") && !strings.EqualFold(name, webrtc.MimeTypeH265) {
		return ""
	}
	// RFC 7798 defaults. Pion's generic H265 matching does not enforce these.
	parameters := map[string]string{
		"profile-space": "0", "profile-id": "1", "tier-flag": "0", "level-id": "93", "tx-mode": "SRST",
	}
	for _, part := range strings.Split(fmtp, ";") {
		if key, value, ok := strings.Cut(part, "="); ok {
			parameters[strings.ToLower(strings.TrimSpace(key))] = strings.TrimSpace(value)
		}
	}
	level, err := strconv.Atoi(parameters["level-id"])
	// A viewer may support a higher level than the publisher.
	if err != nil || level > 255 || level < 180 || (!viewer && level != 180) ||
		parameters["profile-space"] != "0" || parameters["tier-flag"] != "0" ||
		!strings.EqualFold(parameters["tx-mode"], "SRST") {
		return ""
	}
	switch parameters["profile-id"] {
	case "1":
		return videoCodecH265
	case "2":
		return videoCodecH265Main10
	default:
		return ""
	}
}

func videoCodecFromSDP(sdp string, viewer bool) (videoCodec, error) {
	var description pionsdp.SessionDescription
	if err := description.UnmarshalString(sdp); err != nil {
		return "", err
	}
	var selected videoCodec
	for _, media := range description.MediaDescriptions {
		if media.MediaName.Media != "video" {
			continue
		}
		if selected != "" && !viewer {
			return "", errPublisherCodecDuplicate
		}
		payloadNames := make(map[string]string)
		payloadFormats := make(map[string]string)
		for _, attribute := range media.Attributes {
			parts := strings.SplitN(attribute.Value, " ", 2)
			if len(parts) != 2 {
				continue
			}
			switch attribute.Key {
			case "rtpmap":
				payloadNames[parts[0]] = strings.SplitN(strings.TrimSpace(parts[1]), "/", 2)[0]
			case "fmtp":
				payloadFormats[parts[0]] = parts[1]
			}
		}
		var primary videoCodec
		for _, payloadType := range media.MediaName.Formats {
			name := payloadNames[payloadType]
			if strings.EqualFold(name, "rtx") {
				continue
			}
			primary = hevcCodec(name, payloadFormats[payloadType], viewer)
			if primary == "" || (selected != "" && selected != primary) {
				return "", errUnsupportedVideoCodecOffered
			}
			selected = primary
		}
		if primary == "" {
			return "", errSupportedVideoCodecMissing
		}
	}
	if selected == "" {
		return "", errSupportedVideoCodecMissing
	}
	return selected, nil
}

func requireVideoCodec(sdp string, expected videoCodec, viewer bool) error {
	codec, err := videoCodecFromSDP(sdp, viewer)
	if err != nil {
		return err
	}
	if codec != expected {
		return errSupportedVideoCodecMissing
	}
	return nil
}

func headerExtensionIDs(parameters []webrtc.RTPHeaderExtensionParameter) map[string]uint8 {
	result := make(map[string]uint8, len(parameters))
	for _, parameter := range parameters {
		if parameter.ID <= 0 || parameter.ID > 255 || parameter.URI == "" {
			continue
		}
		result[parameter.URI] = uint8(parameter.ID)
	}
	return result
}

func headerExtensionRewrites(
	publisherExtensions map[string]uint8,
	viewerExtensions map[string]uint8,
) map[uint8]uint8 {
	rewrites := make(map[uint8]uint8)
	for uri, publisherID := range publisherExtensions {
		viewerID, ok := viewerExtensions[uri]
		if !ok {
			rewrites[publisherID] = 0
			continue
		}
		rewrites[publisherID] = viewerID
	}
	return rewrites
}

func copyHeaderExtensionMap(input map[string]uint8) map[string]uint8 {
	output := make(map[string]uint8, len(input))
	for key, value := range input {
		output[key] = value
	}
	return output
}

func copyExtensionRewriteMap(input map[uint8]uint8) map[uint8]uint8 {
	output := make(map[uint8]uint8, len(input))
	for key, value := range input {
		output[key] = value
	}
	return output
}
