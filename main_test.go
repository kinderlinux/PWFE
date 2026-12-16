package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestParseSemVer(t *testing.T) {
	tests := []struct {
		name    string
		input   string
		want    semVer
		wantErr bool
	}{
		{name: "release", input: "1.0.0", want: semVer{1, 0, 0}},
		{name: "tag prefix", input: "v2.3.4", want: semVer{2, 3, 4}},
		{name: "whitespace", input: " 10.20.30\n", want: semVer{10, 20, 30}},
		{name: "zero", input: "0.0.0", want: semVer{0, 0, 0}},
		{name: "empty", input: "", wantErr: true},
		{name: "major only", input: "2", wantErr: true},
		{name: "major minor", input: "1.2", wantErr: true},
		{name: "four parts", input: "1.2.3.4", wantErr: true},
		{name: "negative", input: "-1.0.0", wantErr: true},
		{name: "non numeric", input: "1.2.x", wantErr: true},
		{name: "leading zero", input: "01.2.3", wantErr: true},
		{name: "prerelease", input: "1.2.3-rc1", wantErr: true},
		{name: "empty part", input: "1..3", wantErr: true},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			got, err := parseSemVer(test.input)
			if test.wantErr {
				if err == nil {
					t.Fatalf("parseSemVer(%q) beklenen hata, alınan %s", test.input, got)
				}
				return
			}
			if err != nil {
				t.Fatalf("parseSemVer(%q) beklenmeyen hata: %v", test.input, err)
			}
			if got != test.want {
				t.Fatalf("parseSemVer(%q) = %s, istenen %s", test.input, got, test.want)
			}
		})
	}
}

func TestCompareSemVer(t *testing.T) {
	tests := []struct {
		name string
		a, b string
		want int
	}{
		{name: "equal", a: "1.0.0", b: "1.0.0", want: 0},
		{name: "v prefix equal", a: "v1.0.0", b: "1.0.0", want: 0},
		{name: "patch newer", a: "1.0.1", b: "1.0.0", want: 1},
		{name: "patch older", a: "1.0.0", b: "1.0.1", want: -1},
		{name: "minor newer", a: "1.1.0", b: "1.0.9", want: 1},
		{name: "major older", a: "1.9.9", b: "2.0.0", want: -1},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			got := compareSemVer(mustSemVer(test.a), mustSemVer(test.b))
			if got != test.want {
				t.Fatalf("compareSemVer(%s, %s) = %d, istenen %d", test.a, test.b, got, test.want)
			}
		})
	}
}

func TestCurrentVersion(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PWFE_ROOT", dir)

	oldVersion := version
	defer func() { version = oldVersion }()

	version = "dev"
	if err := os.WriteFile(filepath.Join(dir, "version.txt"), []byte("1.0.0\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if got := currentVersion(); got != "1.0.0" {
		t.Fatalf("currentVersion() = %q, istenen 1.0.0", got)
	}

	version = "v2.1.3"
	if got := currentVersion(); got != "2.1.3" {
		t.Fatalf("build-time currentVersion() = %q, istenen 2.1.3", got)
	}
}

func TestInitUpdateStateConvertsRolledBack(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PWFE_ROOT", dir)

	oldVersion := version
	defer func() { version = oldVersion }()
	version = "dev"

	if err := os.WriteFile(filepath.Join(dir, "version.txt"), []byte("1.0.0\n"), 0644); err != nil {
		t.Fatal(err)
	}
	statePath := filepath.Join(dir, updateStateName)
	if err := os.WriteFile(statePath, []byte(`{"status":"rolled_back","goodVersion":"1.0.0","prevVersion":"1.0.0"}`), 0644); err != nil {
		t.Fatal(err)
	}

	initUpdateState()
	state := readUpdateState()
	if state.Status != "healthy" || state.GoodVersion != "1.0.0" || state.PrevVersion != "1.0.0" {
		t.Fatalf("durum = %+v", state)
	}
	if state.InstalledAt.IsZero() {
		t.Fatal("geri alma sonrası InstalledAt belirlenmedi")
	}

	// Sonraki açılışlarda temizlik sayacı sıfırlanmamalı.
	earlier := state.InstalledAt.Add(-24 * time.Hour)
	state.InstalledAt = earlier
	writeUpdateState(state)
	initUpdateState()
	if got := readUpdateState().InstalledAt; !got.Equal(earlier) {
		t.Fatalf("InstalledAt = %s, istenen %s", got, earlier)
	}
}

func TestHandleHealth(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PWFE_ROOT", dir)
	if err := os.WriteFile(filepath.Join(dir, "version.txt"), []byte("1.0.0\n"), 0644); err != nil {
		t.Fatal(err)
	}

	oldVersion := version
	defer func() { version = oldVersion }()
	version = "dev"

	req := httptest.NewRequest(http.MethodGet, "/health", nil)
	rec := httptest.NewRecorder()
	handleHealth(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("HTTP kodu = %d, istenen 200", rec.Code)
	}
	var body struct {
		OK      bool   `json:"ok"`
		Version string `json:"version"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("health JSON: %v", err)
	}
	if !body.OK || body.Version != "1.0.0" {
		t.Fatalf("health yanıtı = %+v", body)
	}
}

func TestHandleUpdateCheck(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PWFE_ROOT", dir)
	if err := os.WriteFile(filepath.Join(dir, "version.txt"), []byte("1.0.0\n"), 0644); err != nil {
		t.Fatal(err)
	}

	oldVersion := version
	defer func() { version = oldVersion }()
	version = "dev"

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/releases/latest" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"tag_name": "v1.2.3",
			"body":     "Yeni sürüm notları",
			"html_url": "https://github.com/kinderlinux/PWFE/releases/tag/v1.2.3",
			"assets":   []map[string]string{},
		})
	}))
	defer srv.Close()
	t.Setenv("PWFE_UPDATE_API", srv.URL+"/releases/latest")

	releaseCache.Lock()
	releaseCache.release = gitHubRelease{}
	releaseCache.fetchedAt = time.Time{}
	releaseCache.Unlock()
	defer func() {
		releaseCache.Lock()
		releaseCache.release = gitHubRelease{}
		releaseCache.fetchedAt = time.Time{}
		releaseCache.Unlock()
	}()

	rec := httptest.NewRecorder()
	handleUpdateCheck(rec, httptest.NewRequest(http.MethodGet, "/api/update/check", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("HTTP kodu = %d, istenen 200: %s", rec.Code, rec.Body.String())
	}

	var body map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("check JSON: %v", err)
	}
	if body["current"] != "1.0.0" || body["latest"] != "1.2.3" || body["available"] != true {
		t.Fatalf("check yanıtı = %v", body)
	}
	if body["notes"] != "Yeni sürüm notları" {
		t.Fatalf("notes = %v", body["notes"])
	}
	if body["html_url"] != "https://github.com/kinderlinux/PWFE/releases/tag/v1.2.3" {
		t.Fatalf("html_url = %v", body["html_url"])
	}
}

func TestHandleUpdateCheckNoRelease(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PWFE_ROOT", dir)
	if err := os.WriteFile(filepath.Join(dir, "version.txt"), []byte("1.0.0\n"), 0644); err != nil {
		t.Fatal(err)
	}

	oldVersion := version
	defer func() { version = oldVersion }()
	version = "dev"

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	defer srv.Close()
	t.Setenv("PWFE_UPDATE_API", srv.URL+"/releases/latest")

	releaseCache.Lock()
	releaseCache.release = gitHubRelease{}
	releaseCache.fetchedAt = time.Time{}
	releaseCache.Unlock()
	defer func() {
		releaseCache.Lock()
		releaseCache.release = gitHubRelease{}
		releaseCache.fetchedAt = time.Time{}
		releaseCache.Unlock()
	}()

	rec := httptest.NewRecorder()
	handleUpdateCheck(rec, httptest.NewRequest(http.MethodGet, "/api/update/check", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("HTTP kodu = %d, istenen 200: %s", rec.Code, rec.Body.String())
	}
	var body map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("check JSON: %v", err)
	}
	if body["current"] != "1.0.0" || body["latest"] != "1.0.0" || body["available"] != false {
		t.Fatalf("check yanıtı = %v", body)
	}
}

func TestVerifyBinary(t *testing.T) {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	binary := []byte("pwfe-test-binary")
	sum := sha256.Sum256(binary)
	checksum := []byte(hex.EncodeToString(sum[:]) + "  pwfe-linux-amd64\n")
	signature := []byte(base64.StdEncoding.EncodeToString(ed25519.Sign(priv, binary)))

	if err := verifyBinary(binary, checksum, signature, pub); err != nil {
		t.Fatalf("geçerli binary doğrulanamadı: %v", err)
	}

	badSum := []byte(strings.Repeat("0", 64) + "\n")
	if err := verifyBinary(binary, badSum, signature, pub); err == nil {
		t.Fatal("hatalı sha256 kabul edildi")
	}
	if err := verifyBinary([]byte("bozulmuş"), checksum, signature, pub); err == nil {
		t.Fatal("bozulmuş binary kabul edildi")
	}
	if err := verifyBinary(binary, checksum, []byte("!!"), pub); err == nil {
		t.Fatal("hatalı imza kabul edildi")
	}
}

func TestNormalizeUpdatePasswordArgs(t *testing.T) {
	tests := []struct {
		name string
		in   []string
		want []string
	}{
		{
			name: "bare flag becomes empty value",
			in:   []string{"pwfe", "--set-update-password"},
			want: []string{"pwfe", "--set-update-password="},
		},
		{
			name: "single dash bare flag",
			in:   []string{"pwfe", "-set-update-password"},
			want: []string{"pwfe", "-set-update-password="},
		},
		{
			name: "flag followed by another flag is treated as value",
			in:   []string{"pwfe", "--set-update-password", "--version"},
			want: []string{"pwfe", "--set-update-password", "--version"},
		},
		{
			name: "password starting with dash preserved",
			in:   []string{"pwfe", "--set-update-password", "-gizli"},
			want: []string{"pwfe", "--set-update-password", "-gizli"},
		},
		{
			name: "value preserved",
			in:   []string{"pwfe", "--set-update-password", "gizli"},
			want: []string{"pwfe", "--set-update-password", "gizli"},
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			got := normalizeUpdatePasswordArgs(append([]string(nil), test.in...))
			if !reflect.DeepEqual(got, test.want) {
				t.Fatalf("normalizeUpdatePasswordArgs(%v) = %v, istenen %v", test.in, got, test.want)
			}
		})
	}
}

func TestUpdatePasswordRoundTrip(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/update.passwd"
	t.Setenv("PWFE_UPDATE_PASSWORD_FILE", path)

	if err := writeUpdatePassword("doğru-şifre"); err != nil {
		t.Fatalf("writeUpdatePassword: %v", err)
	}

	ok, err := verifyUpdatePassword("doğru-şifre")
	if err != nil || !ok {
		t.Fatalf("doğru şifre doğrulanamadı: ok=%v err=%v", ok, err)
	}

	ok, err = verifyUpdatePassword("yanlış")
	if err != nil {
		t.Fatalf("verifyUpdatePassword: %v", err)
	}
	if ok {
		t.Fatal("yanlış şifre kabul edildi")
	}

	if runtime.GOOS != "windows" {
		info, err := os.Stat(path)
		if err != nil {
			t.Fatalf("stat: %v", err)
		}
		if perm := info.Mode().Perm(); perm != 0600 {
			t.Fatalf("şifre dosyası izni = %o, istenen 600", perm)
		}
	}
}

func TestGenerateUpdatePassword(t *testing.T) {
	for _, length := range []int{1, 16, 32} {
		password, err := generateUpdatePassword(length)
		if err != nil {
			t.Fatalf("generateUpdatePassword(%d): %v", length, err)
		}
		if len(password) != length {
			t.Fatalf("uzunluk = %d, istenen %d", len(password), length)
		}
		for _, char := range password {
			if !strings.ContainsRune(passwordAlphabet, char) {
				t.Fatalf("şifre beklenmeyen karakter içeriyor: %q", char)
			}
		}
	}

	if _, err := generateUpdatePassword(0); err == nil {
		t.Fatal("sıfır uzunluk için hata bekleniyordu")
	}
}
