package httpapi

import (
	"errors"
	"io"
	"net/http"
	"time"

	"github.com/tilecast/tilecast/apps/server/internal/auth"
	"github.com/tilecast/tilecast/apps/server/internal/systemupdate"
)

// Updating the server from Studio is an Owner operation: installing a package
// replaces the whole program. The package itself is trusted only because of its
// signature (see package systemupdate).

func (s *server) getSystemUpdate(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"data": s.systemUpdate.Status()})
}

func (s *server) uploadSystemUpdate(w http.ResponseWriter, r *http.Request) {
	// Hundreds of megabytes over a branch-office link take far longer than the
	// server-wide write timeout, which also counts the time spent uploading.
	allowLongResponse(w, 2*time.Hour)
	r.Body = http.MaxBytesReader(w, r.Body, systemupdate.MaxPackageBytes)
	session := r.Context().Value(sessionContextKey).(auth.Session)
	stored, err := s.systemUpdate.Receive(r.Body, session.User.Name)
	if err != nil {
		// A browser reads the answer only after sending the whole file.
		_, _ = io.Copy(io.Discard, r.Body)
		s.recordHTTPAudit(r, s.sessionUserID(r), "system.update_uploaded", "system", "", "", "failure", "A server update file was refused.", map[string]any{"reason": err.Error()}, false)
		s.writeSystemUpdateError(w, r, err)
		return
	}
	s.recordHTTPAudit(r, s.sessionUserID(r), "system.update_uploaded", "system", "", stored.Version, "success", "A server update was uploaded.", map[string]any{"version": stored.Version, "sizeBytes": stored.SizeBytes}, false)
	writeJSON(w, http.StatusCreated, map[string]any{"data": stored})
}

func (s *server) discardSystemUpdate(w http.ResponseWriter, r *http.Request) {
	if err := s.systemUpdate.Discard(); err != nil {
		s.writeSystemUpdateError(w, r, err)
		return
	}
	s.recordHTTPAudit(r, s.sessionUserID(r), "system.update_discarded", "system", "", "", "success", "An uploaded server update was removed.", nil, false)
	writeJSON(w, http.StatusOK, map[string]any{"data": map[string]any{"discarded": true}})
}

func (s *server) applySystemUpdate(w http.ResponseWriter, r *http.Request) {
	if s.backups != nil {
		job, err := s.backups.CurrentJob(r.Context())
		if err != nil {
			s.internalError(w, r, err)
			return
		}
		// Restarting would cut a backup or restore in half.
		if job != nil {
			writeError(w, http.StatusConflict, "backup_job_active", "Another backup or restore job is already running.")
			return
		}
	}
	session := r.Context().Value(sessionContextKey).(auth.Session)
	run, err := s.systemUpdate.Request(session.User.Name)
	if err != nil {
		s.writeSystemUpdateError(w, r, err)
		return
	}
	s.recordHTTPAudit(r, s.sessionUserID(r), "system.update_started", "system", run.ID, run.ToVersion, "success", "A server update was started.", map[string]any{"fromVersion": run.FromVersion, "toVersion": run.ToVersion}, false)
	writeJSON(w, http.StatusAccepted, map[string]any{"data": run})
}

func (s *server) writeSystemUpdateError(w http.ResponseWriter, r *http.Request, err error) {
	var tooLarge *http.MaxBytesError
	switch {
	case errors.Is(err, systemupdate.ErrUnavailable):
		writeError(w, http.StatusConflict, "update_unavailable", "Updating from Studio is not set up on this server.")
	case errors.Is(err, systemupdate.ErrBusy):
		writeError(w, http.StatusConflict, "update_busy", "An update is already being received or installed.")
	case errors.Is(err, systemupdate.ErrNotPackage):
		writeError(w, http.StatusUnprocessableEntity, "update_not_package", "The file is not an LSR signage update.")
	case errors.Is(err, systemupdate.ErrSignature):
		writeError(w, http.StatusUnprocessableEntity, "update_signature_invalid", "The update signature is not valid.")
	case errors.Is(err, systemupdate.ErrCorrupt):
		writeError(w, http.StatusUnprocessableEntity, "update_corrupt", "The update file is damaged or incomplete.")
	case errors.Is(err, systemupdate.ErrOlder):
		writeError(w, http.StatusUnprocessableEntity, "update_older", "The update is older than the installed version.")
	case errors.Is(err, systemupdate.ErrNoPackage):
		writeError(w, http.StatusNotFound, "update_not_uploaded", "No update file has been uploaded.")
	case errors.Is(err, systemupdate.ErrNoSpace):
		writeError(w, http.StatusInsufficientStorage, "update_no_space", "There is not enough disk space for the update.")
	case errors.As(err, &tooLarge):
		writeError(w, http.StatusRequestEntityTooLarge, "update_too_large", "The update file is too large.")
	default:
		s.internalError(w, r, err)
	}
}
