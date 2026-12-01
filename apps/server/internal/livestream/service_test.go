package livestream

import (
	"encoding/binary"
	"testing"
	"time"

	"github.com/google/uuid"
)

type notificationRecorder struct {
	screenID uuid.UUID
	count    int
}

func (r *notificationRecorder) Notify(screenID uuid.UUID, _ map[string]any) bool {
	r.screenID = screenID
	r.count++
	return true
}

func TestSessionLifecycleAndLatestFrameDelivery(t *testing.T) {
	screenID := uuid.New()
	notifier := &notificationRecorder{}
	service := NewService(notifier)
	now := time.Date(2026, 7, 30, 12, 0, 0, 0, time.UTC)
	service.now = func() time.Time { return now }

	session := service.Start(screenID)
	if !session.Active || session.FrameIntervalMillis != 125 || notifier.count != 1 {
		t.Fatalf("unexpected session: %+v notifications=%d", session, notifier.count)
	}
	frames, done, cancel, err := service.Subscribe(screenID, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	defer cancel()

	first := Frame{CapturedAt: now, Width: 640, Height: 360, JPEG: []byte{0xff, 0xd8, 1, 0xff, 0xd9}}
	second := Frame{CapturedAt: now.Add(time.Millisecond), Width: 640, Height: 360, JPEG: []byte{0xff, 0xd8, 2, 0xff, 0xd9}}
	if err := service.Publish(screenID, session.ID, first); err != nil {
		t.Fatal(err)
	}
	if err := service.Publish(screenID, session.ID, second); err != nil {
		t.Fatal(err)
	}
	if received := <-frames; received.JPEG[2] != 2 {
		t.Fatalf("received stale frame: %v", received.JPEG)
	}

	now = now.Add(8 * time.Second)
	if _, err := service.Renew(screenID, session.ID); err != nil {
		t.Fatal(err)
	}
	if notifier.count != 2 {
		t.Fatalf("renew notifications=%d", notifier.count)
	}
	if err := service.End(screenID, session.ID); err != nil {
		t.Fatal(err)
	}
	select {
	case <-done:
	default:
		t.Fatal("subscriber was not stopped")
	}
	if service.Current(screenID).Active {
		t.Fatal("ended session is still active")
	}
}

func TestParseBinaryFrame(t *testing.T) {
	sessionID := uuid.New()
	capturedAt := time.Date(2026, 7, 30, 12, 34, 56, 789000000, time.UTC)
	payload := make([]byte, frameHeader)
	copy(payload[:4], frameMagic[:])
	payload[4] = 1
	copy(payload[5:21], sessionID[:])
	binary.BigEndian.PutUint64(payload[21:29], uint64(capturedAt.UnixMilli()))
	binary.BigEndian.PutUint16(payload[29:31], 640)
	binary.BigEndian.PutUint16(payload[31:33], 360)
	payload = append(payload, 0xff, 0xd8, 1, 2, 0xff, 0xd9)

	parsedID, frame, err := ParseBinaryFrame(payload)
	if err != nil {
		t.Fatal(err)
	}
	if parsedID != sessionID || !frame.CapturedAt.Equal(capturedAt) || frame.Width != 640 || frame.Height != 360 {
		t.Fatalf("parsed %s %+v", parsedID, frame)
	}
}

func TestExpiredSessionStopsSubscribers(t *testing.T) {
	service := NewService(nil)
	now := time.Now().UTC()
	service.now = func() time.Time { return now }
	screenID := uuid.New()
	session := service.Start(screenID)
	_, done, cancel, err := service.Subscribe(screenID, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	defer cancel()

	now = now.Add(LeaseDuration + time.Second)
	if service.Current(screenID).Active {
		t.Fatal("expired session is active")
	}
	select {
	case <-done:
	default:
		t.Fatal("expired session did not stop subscribers")
	}
}

// A second Studio window joins the running stream instead of replacing it;
// the stream stops only when the last viewer leaves.
func TestViewersShareOneSession(t *testing.T) {
	service := NewService(nil)
	now := time.Now().UTC()
	service.now = func() time.Time { return now }
	screenID := uuid.New()

	first := service.Start(screenID)
	_, done, cancel, err := service.Subscribe(screenID, first.ID)
	if err != nil {
		t.Fatal(err)
	}
	defer cancel()
	second := service.Start(screenID)
	if second.ID != first.ID || second.Viewers != 2 {
		t.Fatalf("second viewer got %+v, want session %s with 2 viewers", second, first.ID)
	}
	if err := service.End(screenID, second.ID); err != nil {
		t.Fatal(err)
	}
	select {
	case <-done:
		t.Fatal("one viewer leaving stopped the stream for the other")
	default:
	}
	if current := service.Current(screenID); !current.Active || current.Viewers != 1 {
		t.Fatalf("after one viewer left: %+v", current)
	}
	if err := service.End(screenID, first.ID); err != nil {
		t.Fatal(err)
	}
	select {
	case <-done:
	default:
		t.Fatal("the last viewer leaving did not stop the stream")
	}
}

// A viewer that subscribes after frames were sent sees the newest one at once.
func TestLateSubscriberReceivesLatestFrame(t *testing.T) {
	service := NewService(nil)
	now := time.Now().UTC()
	service.now = func() time.Time { return now }
	screenID := uuid.New()
	session := service.Start(screenID)
	frame := Frame{CapturedAt: now, Width: 320, Height: 180, JPEG: []byte{0xff, 0xd8, 7, 0xff, 0xd9}}
	if err := service.Publish(screenID, session.ID, frame); err != nil {
		t.Fatal(err)
	}
	frames, _, cancel, err := service.Subscribe(screenID, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	defer cancel()
	select {
	case received := <-frames:
		if received.JPEG[2] != 7 {
			t.Fatalf("received %v", received.JPEG)
		}
	default:
		t.Fatal("late subscriber did not receive the latest frame")
	}
	if current := service.Current(screenID); current.LastFrameAt == nil || !current.LastFrameAt.Equal(now) {
		t.Fatalf("lastFrameAt = %v", current.LastFrameAt)
	}

	// A frame the player sent long ago is not replayed as if it were live.
	now = now.Add(replayLatestFrameWithin + time.Second)
	if _, err := service.Renew(screenID, session.ID); err != nil {
		t.Fatal(err)
	}
	stale, _, cancelStale, err := service.Subscribe(screenID, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	defer cancelStale()
	select {
	case received := <-stale:
		t.Fatalf("stale frame replayed: %v", received.JPEG)
	default:
	}
}

// Players time the lease on their own clock from expiresInMillis, so a TV
// whose clock is off still sees how long the lease has left.
func TestSessionReportsRemainingLease(t *testing.T) {
	service := NewService(nil)
	now := time.Now().UTC()
	service.now = func() time.Time { return now }
	screenID := uuid.New()
	session := service.Start(screenID)
	if session.ExpiresInMillis != LeaseDuration.Milliseconds() {
		t.Fatalf("expiresInMillis = %d", session.ExpiresInMillis)
	}
	now = now.Add(5 * time.Second)
	if current := service.Current(screenID); current.ExpiresInMillis != (LeaseDuration - 5*time.Second).Milliseconds() {
		t.Fatalf("expiresInMillis after 5s = %d", current.ExpiresInMillis)
	}
	if idle := service.Current(uuid.New()); idle.ExpiresInMillis != 0 {
		t.Fatalf("inactive session reports a lease: %d", idle.ExpiresInMillis)
	}
}
