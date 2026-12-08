package backup

import "time"

// expiredArchives picks the archives that retention should delete. archives
// must be ordered newest first, as Service.List returns them.
//
// Every backup older than the age limit goes, whatever created it, and
// scheduled backups beyond the count limit go too. Two things always stay:
// the newest complete backup, so a server whose backups stopped working still
// has one, and imported files, which an administrator placed there on purpose.
func expiredArchives(archives []Archive, cfg ScheduleConfig, now time.Time) []Archive {
	cutoff := now.AddDate(0, 0, -cfg.RetentionAgeDays)
	var expired []Archive
	newestKept := false
	scheduled := 0
	for _, archive := range archives {
		complete := archive.Status == "complete"
		overCount := false
		if complete && archive.Kind == KindScheduled {
			scheduled++
			overCount = scheduled > cfg.RetentionCount
		}
		if complete && !newestKept {
			newestKept = true
			continue
		}
		if archive.Kind == KindImported {
			continue
		}
		if overCount || archive.CreatedAt.Before(cutoff) {
			expired = append(expired, archive)
		}
	}
	return expired
}
