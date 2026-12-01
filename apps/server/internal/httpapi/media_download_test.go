package httpapi

import "testing"

func TestAttachmentDispositionKeepsCyrillicName(t *testing.T) {
	got := attachmentDisposition(`Афиша "лето" 2026.jpg`)
	want := `attachment; filename="_____ ______ 2026.jpg"; filename*=UTF-8''%D0%90%D1%84%D0%B8%D1%88%D0%B0%20_%D0%BB%D0%B5%D1%82%D0%BE_%202026.jpg`
	if got != want {
		t.Fatalf("disposition = %s\nwant          %s", got, want)
	}
	if got := attachmentDisposition(""); got != `attachment; filename="media"; filename*=UTF-8''media` {
		t.Fatalf("empty name: %s", got)
	}
}
