package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/tilecast/tilecast/apps/server/internal/devices"
	"github.com/tilecast/tilecast/apps/server/internal/livestream"
)

// A panel whose clock runs ahead of the server must not read the lease as
// already over. Older players compare expiresAt with their own clock, so the
// player endpoint widens it; newer ones time expiresInMillis themselves.
func TestPlayerLiveStreamSessionToleratesFastPanelClock(t *testing.T) {
	screenID := uuid.New()
	s := &server{liveStreams: livestream.NewService(nil)}
	s.liveStreams.Start(screenID)

	request := httptest.NewRequest(http.MethodGet, "/api/v1/player/live-stream-session", nil)
	request = request.WithContext(context.WithValue(request.Context(), deviceContextKey, devices.DevicePrincipal{ScreenID: screenID, Enabled: true}))
	recorder := httptest.NewRecorder()
	s.playerLiveStreamSession(recorder, request)

	var body struct {
		Data livestream.Session `json:"data"`
	}
	if err := json.Unmarshal(recorder.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	panelNow := time.Now().Add(10 * time.Minute) // the panel's clock is 10 minutes fast
	if !body.Data.Active || !body.Data.ExpiresAt.After(panelNow) {
		t.Fatalf("a panel 10 minutes fast reads the lease as over: %+v", body.Data)
	}
	if body.Data.ExpiresInMillis <= 0 || body.Data.ExpiresInMillis > livestream.LeaseDuration.Milliseconds() {
		t.Fatalf("expiresInMillis = %d", body.Data.ExpiresInMillis)
	}
}
