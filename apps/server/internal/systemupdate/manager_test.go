package systemupdate

import (
	"archive/tar"
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func newKey(t *testing.T) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return key
}

// newInstallation lays out the shared folder as install-updater.sh does.
func newInstallation(t *testing.T, key *ecdsa.PrivateKey) (*Manager, string) {
	t.Helper()
	dir := t.TempDir()
	for _, name := range []string{"inbox", "status"} {
		if err := os.Mkdir(filepath.Join(dir, name), 0o750); err != nil {
			t.Fatal(err)
		}
	}
	der, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	if err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(dir, "status", "update-key.pub.pem"), pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der}))
	write(t, filepath.Join(dir, "status", "updater.json"), []byte(`{"protocol": 1}`))
	return New(dir, "1.1.0"), dir
}

func write(t *testing.T, path string, content []byte) {
	t.Helper()
	if err := os.WriteFile(path, content, 0o640); err != nil {
		t.Fatal(err)
	}
}

// buildPackage mirrors scripts/lsr-make-update.sh. tamper changes the bundle
// after the manifest has been signed.
func buildPackage(t *testing.T, key *ecdsa.PrivateKey, version string, tamper bool) []byte {
	t.Helper()
	bundle := bytes.Repeat([]byte("bundle "+version+" "), 4000)
	sum := sha256.Sum256(bundle)
	described, err := json.Marshal(manifest{
		Product: "lsr-signage", Format: 1, Version: version,
		BundleSHA256: hex.EncodeToString(sum[:]), BundleBytes: int64(len(bundle)),
		CreatedAt: "2026-12-07T10:00:00Z", Notes: []string{"Обновление из Studio"},
	})
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(described)
	signature, err := ecdsa.SignASN1(rand.Reader, key, digest[:])
	if err != nil {
		t.Fatal(err)
	}
	if tamper {
		bundle[10] ^= 0xff
	}
	var out bytes.Buffer
	archive := tar.NewWriter(&out)
	for _, part := range []struct {
		name    string
		content []byte
	}{{"manifest.json", described}, {"manifest.sig", signature}, {"bundle.tar.gz", bundle}} {
		if err := archive.WriteHeader(&tar.Header{Name: part.name, Mode: 0o644, Size: int64(len(part.content)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		if _, err := archive.Write(part.content); err != nil {
			t.Fatal(err)
		}
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestReceiveStoresASignedUpdate(t *testing.T) {
	key := newKey(t)
	manager, dir := newInstallation(t, key)
	file := buildPackage(t, key, "1.2.0", false)

	stored, err := manager.Receive(bytes.NewReader(file), "Анна")
	if err != nil {
		t.Fatal(err)
	}
	if stored.Version != "1.2.0" || stored.Reinstall || stored.UploadedBy != "Анна" || len(stored.Notes) != 1 {
		t.Fatalf("unexpected package: %+v", stored)
	}
	// The host verifies the file itself, so it must be stored byte for byte.
	kept, err := os.ReadFile(filepath.Join(dir, "inbox", "package.lsrupdate"))
	if err != nil || !bytes.Equal(kept, file) {
		t.Fatalf("stored file differs from the upload: %v", err)
	}
	status := manager.Status()
	if !status.Available || status.Package == nil || status.Run != nil || status.CurrentVersion != "1.1.0" {
		t.Fatalf("unexpected status: %+v", status)
	}
}

func TestReceiveRefusesBadFiles(t *testing.T) {
	key := newKey(t)
	manager, dir := newInstallation(t, key)
	good := buildPackage(t, key, "1.2.0", false)

	for name, test := range map[string]struct {
		file []byte
		want error
	}{
		"another key":   {buildPackage(t, newKey(t), "1.2.0", false), ErrSignature},
		"changed":       {buildPackage(t, key, "1.2.0", true), ErrCorrupt},
		"cut short":     {good[:len(good)/2], ErrCorrupt},
		"older":         {buildPackage(t, key, "1.0.2", false), ErrOlder},
		"not an update": {[]byte("PK\x03\x04 some other file"), ErrNotPackage},
		"empty":         {nil, ErrNotPackage},
	} {
		if _, err := manager.Receive(bytes.NewReader(test.file), "Анна"); !errors.Is(err, test.want) {
			t.Errorf("%s: got %v, want %v", name, err, test.want)
		}
	}
	left, err := os.ReadDir(filepath.Join(dir, "inbox"))
	if err != nil || len(left) != 0 {
		t.Fatalf("refused files must not stay behind: %v %v", left, err)
	}
	if _, err := manager.Request("Анна"); !errors.Is(err, ErrNoPackage) {
		t.Fatalf("request without a package: %v", err)
	}
}

func TestRequestAndHostState(t *testing.T) {
	key := newKey(t)
	manager, dir := newInstallation(t, key)
	file := buildPackage(t, key, "1.1.0", false)
	stored, err := manager.Receive(bytes.NewReader(file), "Анна")
	if err != nil || !stored.Reinstall {
		t.Fatalf("the installed version can be installed again: %+v %v", stored, err)
	}
	asked, err := manager.Request("Анна")
	if err != nil || asked.State != StateWaiting {
		t.Fatalf("request: %+v %v", asked, err)
	}
	if _, err := manager.Request("Анна"); !errors.Is(err, ErrBusy) {
		t.Fatalf("second request: %v", err)
	}
	if _, err := manager.Receive(bytes.NewReader(file), "Анна"); !errors.Is(err, ErrBusy) {
		t.Fatalf("upload during an installation: %v", err)
	}
	if run := manager.Status().Run; run == nil || run.State != StateWaiting || run.Stalled {
		t.Fatalf("waiting run: %+v", run)
	}
	manager.now = func() time.Time { return time.Now().Add(2 * pickupTimeout) }
	if run := manager.Status().Run; run == nil || !run.Stalled {
		t.Fatalf("a request nobody picks up is stalled: %+v", run)
	}
	manager.now = time.Now

	// The host picks the request up.
	now := time.Now().UTC().Format(time.RFC3339)
	write(t, filepath.Join(dir, "status", "state.json"), []byte(`{"id":"`+asked.ID+`","state":"running","stage":"Распаковка","updatedAt":"`+now+`"}`))
	write(t, filepath.Join(dir, "status", "update.log"), []byte("первая\nвторая\n"))
	if err := os.Remove(filepath.Join(dir, "inbox", "request.json")); err != nil {
		t.Fatal(err)
	}
	status := manager.Status()
	if status.Run == nil || status.Run.State != StateRunning || len(status.Log) != 2 {
		t.Fatalf("running: %+v %v", status.Run, status.Log)
	}
	if err := manager.Discard(); !errors.Is(err, ErrBusy) {
		t.Fatalf("discard while installing: %v", err)
	}
	write(t, filepath.Join(dir, "status", "state.json"), []byte(`{"id":"`+asked.ID+`","state":"failed","updatedAt":"`+now+`"}`))
	if err := manager.Discard(); err != nil {
		t.Fatal(err)
	}
	if manager.Status().Package != nil {
		t.Fatal("the package stays after discard")
	}
}

func TestUnavailableWithoutTheHostService(t *testing.T) {
	for name, manager := range map[string]*Manager{"no folder": New("", "1.1.0"), "empty folder": New(t.TempDir(), "1.1.0")} {
		if manager.Status().Available {
			t.Errorf("%s: reported available", name)
		}
		if _, err := manager.Receive(bytes.NewReader(nil), "Анна"); !errors.Is(err, ErrUnavailable) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestVersion(t *testing.T) {
	if got := New("", "1.1.0").Version(); got != "1.1.0" {
		t.Fatalf("Version() = %q", got)
	}
	var none *Manager
	if got := none.Version(); got != "" {
		t.Fatalf("nil Version() = %q", got)
	}
}

func TestOlder(t *testing.T) {
	for _, test := range []struct {
		candidate, current string
		want               bool
	}{
		{"1.0.2", "1.1.0", true},
		{"1.1.0", "1.1.0", false},
		{"1.1", "1.1.0", false},
		{"1.10.0", "1.9.0", false},
		{"2.0.0", "1.9.9", false},
		{"1.0.0", "dev", false},
	} {
		if got := older(test.candidate, test.current); got != test.want {
			t.Errorf("older(%q, %q) = %v", test.candidate, test.current, got)
		}
	}
}
