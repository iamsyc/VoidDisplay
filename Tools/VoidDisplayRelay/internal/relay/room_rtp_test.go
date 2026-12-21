package relay

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/pion/rtcp"
	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
)

func TestRoomForwardRTPFansOutOnePublisherPacketToViewers(t *testing.T) {
	room := newRoomForTest("2", nil)
	first := &recordingSink{}
	second := &recordingSink{}
	room.subscribers["first"] = newViewerRTPWriter("2", "first", videoCodecH265, first, nil)
	t.Cleanup(room.subscribers["first"].close)
	room.subscribers["second"] = newViewerRTPWriter("2", "second", videoCodecH265, second, nil)
	t.Cleanup(room.subscribers["second"].close)
	defer room.Close()

	packet := &rtp.Packet{
		Header:  rtp.Header{Timestamp: 42, SequenceNumber: 7},
		Payload: []byte{1, 2, 3},
	}
	room.ForwardRTP(packet)

	waitFor(t, func() bool { return first.count() == 1 && second.count() == 1 })
	firstPacket := first.onlyPacket(t)
	secondPacket := second.onlyPacket(t)
	if firstPacket.Timestamp != 42 || secondPacket.Timestamp != 42 {
		t.Fatalf("timestamp fanout mismatch: first=%d second=%d", firstPacket.Timestamp, secondPacket.Timestamp)
	}
	firstPacket.Payload[0] = 99
	if secondPacket.Payload[0] == 99 {
		t.Fatal("viewer packet payloads share backing storage")
	}
	if got := room.forwardedPacketCount.Load(); got != 2 {
		t.Fatalf("forwarded packet count = %d, want 2", got)
	}
}

func TestRoomRemoveViewerStopsFutureRTPForThatViewer(t *testing.T) {
	room := newRoomForTest("2", nil)
	removed := &recordingSink{}
	active := &recordingSink{}
	room.subscribers["removed"] = newViewerRTPWriter("2", "removed", videoCodecH265, removed, nil)
	t.Cleanup(room.subscribers["removed"].close)
	room.subscribers["active"] = newViewerRTPWriter("2", "active", videoCodecH265, active, nil)
	t.Cleanup(room.subscribers["active"].close)
	room.viewers["removed"] = &viewerSession{pc: &fakePeerConnection{}}
	room.pendingViewerICE["removed"] = []webrtc.ICECandidateInit{{Candidate: "candidate:removed"}}
	defer room.Close()

	room.RemoveViewer("removed")
	room.ForwardRTP(&rtp.Packet{Header: rtp.Header{Timestamp: 99}, Payload: []byte{1}})

	waitFor(t, func() bool { return active.count() == 1 })
	if _, found := room.subscribers["removed"]; found || room.forwardedPacketCount.Load() != 1 {
		t.Fatal("removed viewer still had a packet destination")
	}
	if got := removed.count(); got != 0 {
		t.Fatalf("removed viewer received %d packets, want 0", got)
	}
	if got := active.count(); got != 1 {
		t.Fatalf("active viewer received %d packets, want 1", got)
	}
	if _, ok := room.pendingViewerICE["removed"]; ok {
		t.Fatal("removed viewer kept pending ICE candidates")
	}
}

func TestRoomSnapshotCountsSubscriberCodecs(t *testing.T) {
	room := newRoomForTest("2", nil)
	room.subscribers["h265-a"] = newViewerRTPWriter("2", "h265-a", videoCodecH265, &recordingSink{}, nil)
	t.Cleanup(room.subscribers["h265-a"].close)
	room.subscribers["h265-b"] = newViewerRTPWriter("2", "h265-b", videoCodecH265, &recordingSink{}, nil)
	t.Cleanup(room.subscribers["h265-b"].close)
	room.subscribers["h265-c"] = newViewerRTPWriter("2", "h265-c", videoCodecH265, &recordingSink{}, nil)
	t.Cleanup(room.subscribers["h265-c"].close)
	defer room.Close()

	snapshot := room.Snapshot()

	if snapshot.SubscriberCodecCounts["h265"] != 3 {
		t.Fatalf("H265 subscriber count = %d, want 3", snapshot.SubscriberCodecCounts["h265"])
	}
}

func TestRoomIgnoresStalePublisherCandidate(t *testing.T) {
	room := newRoomForTest("2", nil)
	pc := &fakePeerConnection{}
	room.publisher = &publisherSession{id: "current", pc: pc}

	if err := room.AddPublisherCandidate("stale", webrtc.ICECandidateInit{Candidate: "candidate:publisher"}); err != nil {
		t.Fatalf("AddPublisherCandidate returned error: %v", err)
	}

	if got := len(pc.addedCandidates()); got != 0 {
		t.Fatalf("added stale publisher ICE count = %d, want 0", got)
	}
}

func TestRoomPublisherTrackStoppedClearsOnlyMatchingActiveCodec(t *testing.T) {
	room := newRoomForTest("2", nil)
	room.publisher = &publisherSession{id: "publisher-1", pc: &fakePeerConnection{}}
	room.publisherSSRCs[videoCodecH265] = 1234
	room.publisherExtensions[videoCodecH265] = map[string]uint8{"h265-extension": 3}

	room.publisherTrackStopped("publisher-1", videoCodecH265, 9999)
	if room.publisherSSRCs[videoCodecH265] != 1234 {
		t.Fatalf("H265 SSRC cleared for nonmatching SSRC")
	}

	room.publisherTrackStopped("publisher-1", videoCodecH265, 1234)
	if _, ok := room.publisherSSRCs[videoCodecH265]; ok {
		t.Fatal("H265 SSRC kept after matching track stopped")
	}
	if _, ok := room.publisherExtensions[videoCodecH265]; ok {
		t.Fatal("H265 extensions kept after matching track stopped")
	}
}

func TestRoomBuffersViewerCandidateBeforeViewerExists(t *testing.T) {
	room := newRoomForTest("2", nil)

	if err := room.AddViewerCandidate("viewer-1", webrtc.ICECandidateInit{Candidate: "candidate:viewer"}); err != nil {
		t.Fatalf("AddViewerCandidate returned error: %v", err)
	}

	if got := len(room.pendingViewerICE["viewer-1"]); got != 1 {
		t.Fatalf("pending viewer ICE count = %d, want 1", got)
	}
}

func TestRoomViewerAdmissionIsBounded(t *testing.T) {
	room := newRoomForTest("2", nil)
	for index := 0; index < maxViewersPerRoom; index++ {
		clientID := fmt.Sprintf("viewer-%d", index)
		if err := room.AddViewerCandidate(clientID, webrtc.ICECandidateInit{Candidate: "candidate:1"}); err != nil {
			t.Fatalf("AddViewerCandidate %d returned error: %v", index, err)
		}
	}
	if err := room.AddViewerCandidate("overflow", webrtc.ICECandidateInit{Candidate: "candidate:1"}); err == nil || err.Error() != "viewer_limit_reached" {
		t.Fatalf("overflow candidate error = %v, want viewer_limit_reached", err)
	}
}

func TestRoomApplyPendingICECandidates(t *testing.T) {
	room := newRoomForTest("2", nil)
	pc := &fakePeerConnection{}
	candidates := []webrtc.ICECandidateInit{
		{Candidate: "candidate:1"},
		{Candidate: "candidate:2"},
	}

	room.applyICECandidates("viewer-1", pc, candidates)

	added := pc.addedCandidates()
	if len(added) != 2 {
		t.Fatalf("added ICE candidate count = %d, want 2", len(added))
	}
	if added[0].Candidate != "candidate:1" || added[1].Candidate != "candidate:2" {
		t.Fatalf("added ICE candidates = %#v", added)
	}
}

func TestRoomForwardFeedbackRetargetsPLIAndFIRAndNACKToPublisherSSRC(t *testing.T) {
	pc := &fakePeerConnection{}
	room := newRoomForTest("2", nil)
	room.publisher = &publisherSession{id: "publisher-1", pc: pc}
	room.publisherSSRCs[videoCodecH265] = 1234

	room.forwardFeedback(videoCodecH265, []rtcp.Packet{
		&rtcp.PictureLossIndication{SenderSSRC: 1, MediaSSRC: 55},
		&rtcp.FullIntraRequest{
			SenderSSRC: 2,
			MediaSSRC:  56,
			FIR:        []rtcp.FIREntry{{SSRC: 56, SequenceNumber: 9}},
		},
		&rtcp.TransportLayerNack{
			SenderSSRC: 3,
			MediaSSRC:  57,
			Nacks:      []rtcp.NackPair{{PacketID: 100}},
		},
	})

	packets := pc.writtenRTCP()
	if len(packets) != 3 {
		t.Fatalf("written RTCP count = %d, want 3", len(packets))
	}
	pli, ok := packets[0].(*rtcp.PictureLossIndication)
	if !ok || pli.MediaSSRC != 1234 {
		t.Fatalf("PLI retarget mismatch: %#v", packets[0])
	}
	fir, ok := packets[1].(*rtcp.FullIntraRequest)
	if !ok || fir.MediaSSRC != 1234 || fir.FIR[0].SSRC != 1234 {
		t.Fatalf("FIR retarget mismatch: %#v", packets[1])
	}
	nack, ok := packets[2].(*rtcp.TransportLayerNack)
	if !ok || nack.MediaSSRC != 1234 || nack.Nacks[0].PacketID != 100 {
		t.Fatalf("NACK retarget mismatch: %#v", packets[2])
	}
	if got := room.pliForwardCount.Load(); got != 1 {
		t.Fatalf("PLI count = %d, want 1", got)
	}
	if got := room.firForwardCount.Load(); got != 1 {
		t.Fatalf("FIR count = %d, want 1", got)
	}
	if got := room.nackForwardCount.Load(); got != 1 {
		t.Fatalf("NACK count = %d, want 1", got)
	}
}

func TestRoomStalePublisherStopAndRTPDoNotAffectCurrentPublisher(t *testing.T) {
	room := newRoomForTest("2", nil)
	pc := &fakePeerConnection{}
	sink := &recordingSink{}
	room.publisher = &publisherSession{id: "current", pc: pc}
	room.subscribers["viewer"] = newViewerRTPWriter("2", "viewer", videoCodecH265, sink, nil)
	t.Cleanup(room.subscribers["viewer"].close)
	defer room.Close()

	room.StopPublisher("stale")
	forwarded := room.ForwardRTPFromPublisher("stale", videoCodecH265, &rtp.Packet{
		Header:  rtp.Header{Timestamp: 77},
		Payload: []byte{1},
	})

	if forwarded {
		t.Fatal("stale publisher RTP was forwarded")
	}
	if pc.isClosed() {
		t.Fatal("stale publisher stop closed current publisher")
	}
	if room.forwardedPacketCount.Load() != 0 {
		t.Fatal("stale publisher packet was enqueued")
	}
	if got := sink.count(); got != 0 {
		t.Fatalf("stale publisher packet count = %d, want 0", got)
	}
}

func TestRoomSlowViewerDropsOnlyThatViewer(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	room := newRoomForTest("2", nil)
	defer room.Close()

	slowEntered := make(chan struct{}, 1)
	slow := rtpSinkFunc(func(_ *rtp.Packet) error {
		select {
		case slowEntered <- struct{}{}:
		case <-ctx.Done():
			return ctx.Err()
		}
		<-ctx.Done()
		return ctx.Err()
	})
	delivered := make(chan uint32, 1)
	active := rtpSinkFunc(func(packet *rtp.Packet) error {
		select {
		case delivered <- packet.Timestamp:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	})
	room.subscribers["slow"] = newViewerRTPWriter("2", "slow", videoCodecH265, slow, nil)
	defer room.subscribers["slow"].close()
	room.subscribers["active"] = newViewerRTPWriter("2", "active", videoCodecH265, active, nil)
	defer room.subscribers["active"].close()

	for index := 0; index < subscriberRTPQueueSize+20; index++ {
		room.ForwardRTP(&rtp.Packet{
			Header:  rtp.Header{Timestamp: uint32(index)},
			Payload: []byte{1},
		})
		if index == 0 {
			select {
			case <-slowEntered:
			case <-ctx.Done():
				t.Fatal("slow writer did not enter its first write")
			}
		}
		select {
		case timestamp := <-delivered:
			if timestamp != uint32(index) {
				t.Fatalf("active viewer received timestamp %d, want %d", timestamp, index)
			}
		case <-ctx.Done():
			t.Fatalf("active viewer stalled on packet %d", index)
		}
	}

	snapshot := room.Snapshot()
	// One packet is in the slow sink and the rest fill its queue. All active writes were observed.
	if snapshot.DroppedPacketCount != 19 || snapshot.SlowSubscriberCount != 1 || ctx.Err() != nil {
		t.Fatalf("dropped=%d slow viewers=%d deadline=%v", snapshot.DroppedPacketCount, snapshot.SlowSubscriberCount, ctx.Err())
	}
}

func TestPublisherReplacementDoesNotRetargetOldPackets(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	room := newRoomForTest("generation", nil)
	entered := make(chan uint32, 1)
	resume := make(chan struct{})
	oldDelivery := make(chan uint32, 2)
	newDelivery := make(chan uint32, 3)
	old := newViewerRTPWriter("generation", "viewer", videoCodecH265, rtpSinkFunc(func(packet *rtp.Packet) error {
		entered <- packet.Timestamp
		select {
		case <-resume:
			oldDelivery <- packet.Timestamp
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	}), nil)
	defer old.close()
	next := newViewerRTPWriter("generation", "viewer", videoCodecH265, rtpSinkFunc(func(packet *rtp.Packet) error {
		newDelivery <- packet.Timestamp
		return nil
	}), nil)
	defer next.close()
	replace := func(id string, writer *viewerRTPWriter) {
		room.mu.Lock()
		defer room.mu.Unlock()
		room.publisher = &publisherSession{id: id}
		room.subscribers["viewer"] = writer
	}
	send := func(id string, timestamp uint32) bool {
		return room.ForwardRTPFromPublisher(id, videoCodecH265, &rtp.Packet{
			Header: rtp.Header{Timestamp: timestamp}, Payload: []byte{1},
		})
	}
	expect := func(source <-chan uint32, want uint32) {
		t.Helper()
		select {
		case got := <-source:
			if got != want {
				t.Fatalf("received timestamp %d, want %d", got, want)
			}
		case <-ctx.Done():
			t.Fatalf("missing timestamp %d", want)
		}
	}

	replace("old", old)
	if !send("old", 10) {
		t.Fatal("initial publisher rejected")
	}
	select {
	case stamp := <-newDelivery:
		t.Fatalf("old packet %d reached replacement", stamp)
	case stamp := <-entered:
		if stamp != 10 {
			t.Fatalf("old writer received timestamp %d, want 10", stamp)
		}
	case <-ctx.Done():
		t.Fatal("old writer never entered")
	}
	// The old writer is still inside WriteRTP while its replacement delivers.
	replace("next", next)
	if send("old", 10) || !send("next", 11) {
		t.Fatal("publisher generation check failed")
	}
	expect(newDelivery, 11)
	close(resume)
	expect(oldDelivery, 10)
	if !send("next", 12) {
		t.Fatal("replacement rejected")
	}
	expect(newDelivery, 12)
}
