package backup

import (
	"slices"
	"testing"
	"time"
)

func TestExpiredArchives(t *testing.T) {
	now := time.Date(2026, 12, 8, 12, 0, 0, 0, time.UTC)
	archive := func(name string, kind Kind, status string, daysAgo int) Archive {
		return Archive{FileName: name, Kind: kind, Status: status, CreatedAt: now.AddDate(0, 0, -daysAgo)}
	}
	names := func(archives []Archive) []string {
		var out []string
		for _, a := range archives {
			out = append(out, a.FileName)
		}
		return out
	}
	cfg := ScheduleConfig{RetentionCount: 7, RetentionAgeDays: 30}

	for _, test := range []struct {
		name     string
		archives []Archive
		want     []string
	}{
		{
			name: "everything older than a month goes, whatever made it",
			archives: []Archive{
				archive("new", KindScheduled, "complete", 2),
				archive("week", KindManual, "complete", 29),
				archive("old-scheduled", KindScheduled, "complete", 31),
				archive("old-manual", KindManual, "complete", 40),
				archive("old-restore", KindPreRestore, "complete", 50),
				archive("old-missing", KindScheduled, "missing", 60),
			},
			want: []string{"old-scheduled", "old-manual", "old-restore", "old-missing"},
		},
		{
			name: "the newest complete backup survives when all are old",
			archives: []Archive{
				archive("broken", KindScheduled, "missing", 35),
				archive("last-good", KindScheduled, "complete", 45),
				archive("older", KindScheduled, "complete", 60),
			},
			want: []string{"broken", "older"},
		},
		{
			name: "imported files are left to the administrator",
			archives: []Archive{
				archive("new", KindScheduled, "complete", 1),
				archive("imported", KindImported, "complete", 400),
				archive("unknown", KindImported, "unrecognized", 400),
			},
			want: nil,
		},
	} {
		if got := names(expiredArchives(test.archives, cfg, now)); !slices.Equal(got, test.want) {
			t.Errorf("%s: deleted %v, want %v", test.name, got, test.want)
		}
	}

	overCount := []Archive{
		archive("s1", KindScheduled, "complete", 1),
		archive("m", KindManual, "complete", 2),
		archive("s2", KindScheduled, "complete", 8),
		archive("s3", KindScheduled, "complete", 15),
	}
	got := names(expiredArchives(overCount, ScheduleConfig{RetentionCount: 2, RetentionAgeDays: 30}, now))
	if !slices.Equal(got, []string{"s3"}) {
		t.Errorf("count limit: deleted %v, want [s3]", got)
	}
}
