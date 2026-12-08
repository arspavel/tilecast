// Package systemupdate receives a signed update of the LSR signage server,
// uploaded in Studio, and hands it to the updater service on the host.
//
// The server cannot replace its own container, and must not be able to run
// anything on the host. It only stores a package whose signature it has checked
// and asks for it to be installed. The host service checks the signature again,
// with its own copy of the key, before running anything.
//
// The folder shared with the host has two parts: inbox, which the server
// writes (the package and the request), and status, which only the host writes
// (the key, the state of the installation and its log).
package systemupdate

import (
	"archive/tar"
	"bytes"
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/google/uuid"
)

const (
	// MaxPackageBytes bounds an uploaded update file.
	MaxPackageBytes int64 = 4 << 30

	protocol          = 1
	maxManifestBytes  = 64 << 10
	maxSignatureBytes = 1 << 10
	logTailBytes      = 64 << 10
	logTailLines      = 200
	// A request the updater has not picked up after this long means the
	// service on the host is not running.
	pickupTimeout = time.Minute
	// A run that has reported nothing for this long was interrupted.
	runTimeout = 2 * time.Hour
)

// Run states. "waiting" is a request the host has not picked up yet; the other
// states are written by the host.
const (
	StateWaiting    = "waiting"
	StateRunning    = "running"
	StateSucceeded  = "succeeded"
	StateFailed     = "failed"
	StateRolledBack = "rolled_back"
)

var (
	ErrUnavailable = errors.New("updating from Studio is not set up on this server")
	ErrBusy        = errors.New("an update is already being received or installed")
	ErrNotPackage  = errors.New("the file is not an LSR signage update")
	ErrSignature   = errors.New("the update signature is not valid")
	ErrCorrupt     = errors.New("the update file is damaged or incomplete")
	ErrOlder       = errors.New("the update is older than the installed version")
	ErrNoPackage   = errors.New("no update file has been uploaded")
	ErrNoSpace     = errors.New("not enough disk space for the update")
)

var versionPattern = regexp.MustCompile(`^[0-9]+(\.[0-9]+)*([.-][A-Za-z0-9]+)*$`)

type manifest struct {
	Product      string   `json:"product"`
	Format       int      `json:"format"`
	Version      string   `json:"version"`
	BundleSHA256 string   `json:"bundleSha256"`
	BundleBytes  int64    `json:"bundleBytes"`
	CreatedAt    string   `json:"createdAt"`
	Notes        []string `json:"notes"`
}

// Package is an uploaded update waiting to be installed.
type Package struct {
	Version    string    `json:"version"`
	SizeBytes  int64     `json:"sizeBytes"`
	Notes      []string  `json:"notes"`
	CreatedAt  string    `json:"createdAt"`
	UploadedAt time.Time `json:"uploadedAt"`
	UploadedBy string    `json:"uploadedBy"`
	// Reinstall marks a package of the version already installed.
	Reinstall bool `json:"reinstall"`
}

// Run is one installation, current or last finished.
type Run struct {
	ID          string `json:"id"`
	State       string `json:"state"`
	Stage       string `json:"stage"`
	Message     string `json:"message"`
	FromVersion string `json:"fromVersion"`
	ToVersion   string `json:"toVersion"`
	StartedAt   string `json:"startedAt"`
	UpdatedAt   string `json:"updatedAt"`
	FinishedAt  string `json:"finishedAt"`
	// Stalled means the host service has stopped answering.
	Stalled bool `json:"stalled"`
}

// Status is what Studio shows.
type Status struct {
	Available      bool     `json:"available"`
	CurrentVersion string   `json:"currentVersion"`
	Package        *Package `json:"package"`
	Run            *Run     `json:"run"`
	Log            []string `json:"log"`
}

type request struct {
	ID          string    `json:"id"`
	Version     string    `json:"version"`
	RequestedBy string    `json:"requestedBy"`
	RequestedAt time.Time `json:"requestedAt"`
}

// Manager owns the folder shared with the updater service.
type Manager struct {
	dir     string
	version string
	// changes serializes everything that writes the inbox.
	changes sync.Mutex
	now     func() time.Time
}

// New returns a Manager. An empty dir means the installation has no updater.
func New(dir, currentVersion string) *Manager {
	return &Manager{dir: dir, version: currentVersion, now: time.Now}
}

// Version is the bundle this server was installed from, or "" outside a bundle.
func (m *Manager) Version() string {
	if m == nil {
		return ""
	}
	return m.version
}

func (m *Manager) inbox(name string) string  { return filepath.Join(m.dir, "inbox", name) }
func (m *Manager) status(name string) string { return filepath.Join(m.dir, "status", name) }

// publicKey returns the key the host installed. It is also the proof that the
// updater service has been set up.
func (m *Manager) publicKey() (*ecdsa.PublicKey, error) {
	if m.dir == "" {
		return nil, ErrUnavailable
	}
	var installed struct {
		Protocol int `json:"protocol"`
	}
	if err := readJSON(m.status("updater.json"), &installed); err != nil || installed.Protocol != protocol {
		return nil, ErrUnavailable
	}
	raw, err := os.ReadFile(m.status("update-key.pub.pem"))
	if err != nil {
		return nil, ErrUnavailable
	}
	block, _ := pem.Decode(raw)
	if block == nil {
		return nil, ErrUnavailable
	}
	parsed, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		return nil, ErrUnavailable
	}
	key, ok := parsed.(*ecdsa.PublicKey)
	if !ok {
		return nil, ErrUnavailable
	}
	return key, nil
}

func (m *Manager) available() bool {
	if _, err := m.publicKey(); err != nil {
		return false
	}
	probe, err := os.CreateTemp(filepath.Join(m.dir, "inbox"), ".probe-*")
	if err != nil {
		return false
	}
	_ = probe.Close()
	_ = os.Remove(probe.Name())
	return true
}

// Status reports the uploaded package and the current or last installation.
func (m *Manager) Status() Status {
	status := Status{CurrentVersion: m.version, Log: []string{}}
	if m.dir == "" {
		return status
	}
	status.Available = m.available()
	status.Package = m.stored()
	status.Run = m.run()
	if status.Run != nil && status.Run.State != StateWaiting {
		status.Log = tail(m.status("update.log"))
	}
	return status
}

func (m *Manager) stored() *Package {
	if _, err := os.Stat(m.inbox("package.lsrupdate")); err != nil {
		return nil
	}
	var stored Package
	if err := readJSON(m.inbox("package.json"), &stored); err != nil {
		return nil
	}
	stored.Reinstall = stored.Version == m.version
	return &stored
}

func (m *Manager) run() *Run {
	var last *Run
	var written Run
	if err := readJSON(m.status("state.json"), &written); err == nil && written.State != "" {
		last = &written
	}
	var asked request
	if err := readJSON(m.inbox("request.json"), &asked); err == nil && asked.ID != "" {
		if last == nil || last.ID != asked.ID {
			at := asked.RequestedAt.UTC().Format(time.RFC3339)
			return &Run{
				ID: asked.ID, State: StateWaiting, FromVersion: m.version, ToVersion: asked.Version,
				StartedAt: at, UpdatedAt: at,
				Stalled: m.now().Sub(asked.RequestedAt) > pickupTimeout,
			}
		}
	}
	if last != nil && last.State == StateRunning {
		updated, err := time.Parse(time.RFC3339, last.UpdatedAt)
		last.Stalled = err == nil && m.now().Sub(updated) > runTimeout
	}
	return last
}

func (m *Manager) installing() bool {
	run := m.run()
	return run != nil && !run.Stalled && (run.State == StateRunning || run.State == StateWaiting)
}

// Receive stores an uploaded update after checking its signature and contents.
// It replaces a package uploaded earlier.
func (m *Manager) Receive(body io.Reader, uploadedBy string) (Package, error) {
	key, err := m.publicKey()
	if err != nil {
		return Package{}, err
	}
	if !m.changes.TryLock() {
		return Package{}, ErrBusy
	}
	defer m.changes.Unlock()
	if m.installing() {
		return Package{}, ErrBusy
	}
	// Only one upload runs at a time, so a leftover is from an interrupted one.
	leftovers, _ := filepath.Glob(m.inbox("upload-*.part"))
	for _, leftover := range leftovers {
		_ = os.Remove(leftover)
	}
	file, err := os.CreateTemp(filepath.Join(m.dir, "inbox"), "upload-*.part")
	if err != nil {
		return Package{}, fmt.Errorf("create update file: %w", err)
	}
	kept := false
	defer func() {
		_ = file.Close()
		if !kept {
			_ = os.Remove(file.Name())
		}
	}()

	spool := &recordingWriter{target: file}
	source := &recordingReader{source: body}
	stream := io.TeeReader(source, spool)
	described, err := m.verify(stream, key)
	if err == nil {
		// The archive's trailing padding belongs to the stored file too.
		_, err = io.Copy(io.Discard, stream)
	}
	switch {
	case errors.Is(spool.err, syscall.ENOSPC):
		return Package{}, ErrNoSpace
	case spool.err != nil:
		return Package{}, fmt.Errorf("store update file: %w", spool.err)
	case source.err != nil:
		// The connection broke or the file is over the size limit.
		return Package{}, fmt.Errorf("receive update file: %w", source.err)
	case err != nil:
		return Package{}, err
	}
	if err := file.Sync(); err != nil {
		return Package{}, fmt.Errorf("store update file: %w", err)
	}
	info, err := file.Stat()
	if err != nil {
		return Package{}, err
	}
	if err := os.Rename(file.Name(), m.inbox("package.lsrupdate")); err != nil {
		return Package{}, fmt.Errorf("keep update file: %w", err)
	}
	kept = true
	stored := Package{
		Version: described.Version, SizeBytes: info.Size(), Notes: described.Notes, CreatedAt: described.CreatedAt,
		UploadedAt: m.now().UTC(), UploadedBy: uploadedBy,
	}
	if stored.Notes == nil {
		stored.Notes = []string{}
	}
	if err := writeJSONFile(m.inbox("package.json"), stored); err != nil {
		return Package{}, err
	}
	stored.Reinstall = stored.Version == m.version
	return stored, nil
}

// verify reads a package: manifest.json, manifest.sig, bundle.tar.gz.
func (m *Manager) verify(stream io.Reader, key *ecdsa.PublicKey) (manifest, error) {
	var described manifest
	archive := tar.NewReader(stream)
	raw, err := member(archive, "manifest.json", maxManifestBytes)
	if err != nil {
		return described, ErrNotPackage
	}
	signature, err := member(archive, "manifest.sig", maxSignatureBytes)
	if err != nil {
		return described, ErrNotPackage
	}
	digest := sha256.Sum256(raw)
	if !ecdsa.VerifyASN1(key, digest[:], signature) {
		return described, ErrSignature
	}
	if err := json.Unmarshal(raw, &described); err != nil {
		return described, ErrNotPackage
	}
	if described.Product != "lsr-signage" || described.Format != 1 || !versionPattern.MatchString(described.Version) {
		return described, ErrNotPackage
	}
	if older(described.Version, m.version) {
		return described, ErrOlder
	}
	header, err := archive.Next()
	if err != nil || header.Name != "bundle.tar.gz" || header.Size != described.BundleBytes {
		return described, ErrCorrupt
	}
	hash := sha256.New()
	if _, err := io.Copy(hash, archive); err != nil {
		return described, ErrCorrupt
	}
	if !strings.EqualFold(hex.EncodeToString(hash.Sum(nil)), described.BundleSHA256) {
		return described, ErrCorrupt
	}
	if _, err := archive.Next(); !errors.Is(err, io.EOF) {
		return described, ErrNotPackage
	}
	return described, nil
}

func member(archive *tar.Reader, name string, limit int64) ([]byte, error) {
	header, err := archive.Next()
	if err != nil {
		return nil, err
	}
	if header.Name != name || header.Typeflag != tar.TypeReg || header.Size > limit {
		return nil, ErrNotPackage
	}
	var content bytes.Buffer
	if _, err := io.Copy(&content, archive); err != nil {
		return nil, err
	}
	return content.Bytes(), nil
}

// Discard removes the uploaded package, cancelling a request the host has not
// picked up.
func (m *Manager) Discard() error {
	if !m.changes.TryLock() {
		return ErrBusy
	}
	defer m.changes.Unlock()
	if run := m.run(); run != nil && run.State == StateRunning && !run.Stalled {
		return ErrBusy
	}
	for _, name := range []string{"request.json", "package.json", "package.lsrupdate"} {
		if err := os.Remove(m.inbox(name)); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("remove update file: %w", err)
		}
	}
	return nil
}

// Request asks the host to install the uploaded package.
func (m *Manager) Request(requestedBy string) (Run, error) {
	if !m.available() {
		return Run{}, ErrUnavailable
	}
	if !m.changes.TryLock() {
		return Run{}, ErrBusy
	}
	defer m.changes.Unlock()
	if m.installing() {
		return Run{}, ErrBusy
	}
	stored := m.stored()
	if stored == nil {
		return Run{}, ErrNoPackage
	}
	asked := request{ID: uuid.NewString(), Version: stored.Version, RequestedBy: requestedBy, RequestedAt: m.now().UTC()}
	if err := writeJSONFile(m.inbox("request.json"), asked); err != nil {
		return Run{}, err
	}
	at := asked.RequestedAt.Format(time.RFC3339)
	return Run{ID: asked.ID, State: StateWaiting, FromVersion: m.version, ToVersion: asked.Version, StartedAt: at, UpdatedAt: at}, nil
}

// older reports whether candidate is a lower version than current. Installing
// an older server over a newer database is not supported. A current version
// that is not numeric (a development build) accepts anything.
func older(candidate, current string) bool {
	have := numbers(current)
	if len(have) == 0 {
		return false
	}
	offered := numbers(candidate)
	for i := 0; i < len(have) || i < len(offered); i++ {
		var a, b int
		if i < len(offered) {
			a = offered[i]
		}
		if i < len(have) {
			b = have[i]
		}
		if a != b {
			return a < b
		}
	}
	return false
}

func numbers(version string) []int {
	var out []int
	for _, part := range strings.FieldsFunc(version, func(r rune) bool { return r == '.' || r == '-' }) {
		number, err := strconv.Atoi(part)
		if err != nil {
			break
		}
		out = append(out, number)
	}
	return out
}

func readJSON(path string, into any) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	return json.NewDecoder(io.LimitReader(file, maxManifestBytes*2)).Decode(into)
}

// writeJSONFile replaces a file in one step, so the host never reads half of it.
func writeJSONFile(path string, value any) error {
	encoded, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	temporary := path + ".tmp"
	if err := os.WriteFile(temporary, append(encoded, '\n'), 0o640); err != nil {
		return fmt.Errorf("write %s: %w", filepath.Base(path), err)
	}
	if err := os.Rename(temporary, path); err != nil {
		return fmt.Errorf("write %s: %w", filepath.Base(path), err)
	}
	return nil
}

func tail(path string) []string {
	file, err := os.Open(path)
	if err != nil {
		return []string{}
	}
	defer file.Close()
	if info, err := file.Stat(); err == nil && info.Size() > logTailBytes {
		if _, err := file.Seek(-logTailBytes, io.SeekEnd); err != nil {
			return []string{}
		}
	}
	raw, err := io.ReadAll(io.LimitReader(file, logTailBytes))
	if err != nil {
		return []string{}
	}
	text := strings.TrimRight(strings.ToValidUTF8(string(raw), ""), "\n")
	if text == "" {
		return []string{}
	}
	lines := strings.Split(text, "\n")
	if len(lines) > logTailLines {
		lines = lines[len(lines)-logTailLines:]
	}
	return lines
}

type recordingWriter struct {
	target io.Writer
	err    error
}

func (w *recordingWriter) Write(p []byte) (int, error) {
	n, err := w.target.Write(p)
	if err != nil {
		w.err = err
	}
	return n, err
}

type recordingReader struct {
	source io.Reader
	err    error
}

func (r *recordingReader) Read(p []byte) (int, error) {
	n, err := r.source.Read(p)
	if err != nil && !errors.Is(err, io.EOF) {
		r.err = err
	}
	return n, err
}
