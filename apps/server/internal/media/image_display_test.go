package media

import "testing"

func TestImageNeedsDisplayVariant(t *testing.T) {
	for _, test := range []struct {
		width, height int
		animated      bool
		want          bool
	}{
		{1920, 1080, false, false},
		{3840, 2160, false, false},
		{7000, 4000, false, true}, // a print poster
		{3508, 2480, false, true}, // A4 at 300 dpi: too tall for a landscape panel
		{2160, 3840, false, false}, // a portrait panel's full size
		{2480, 3508, false, true},
		{8000, 8000, true, false}, // animated images are left alone
	} {
		if got := ImageNeedsDisplayVariant(test.width, test.height, test.animated); got != test.want {
			t.Errorf("%dx%d animated=%t: got %t, want %t", test.width, test.height, test.animated, got, test.want)
		}
	}
}
