package main

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// version, derleme sırasında -ldflags "-X main.version=1.0.0" ile set edilir.
var version = "dev"

const (
	defaultUpdateRepo    = "kinderlinux/PWFE"
	binaryAssetName      = "pwfe-linux-amd64"
	updatePublicKeyB64   = "s2IHVbpwkAW4QTAAI6BHeImQzLh1X7gH+aj/LuvqhyE="
	updateCheckTTL       = 5 * time.Minute
	maxReleaseBytes      = 2 << 20
	maxAssetBytes        = 64 << 20
	maxNoteRunes         = 2000
	maxUpdateAttempts    = 5
	updateAttemptWindow  = 5 * time.Minute
	updatePasswordHeader = "X-PWFE-Update-Password"

	updateStateName          = "update-state.json"
	healthChecksRequired     = 5
	healthFailuresToRollback = 2
	healthCheckInterval      = 5 * time.Second
	backupCleanupAfter       = 5 * 24 * time.Hour
	maintenanceInterval      = 24 * time.Hour
)

var (
	errPasswordNotConfigured = errors.New("güncelleme şifresi belirlenmemiş")
	errNoRelease             = errors.New("henüz release yayınlanmadı")
)

// semVer, MAJOR.MINOR.PATCH biçiminde bir sürümdür.
type semVer struct {
	Major int
	Minor int
	Patch int
}

func (v semVer) String() string {
	return fmt.Sprintf("%d.%d.%d", v.Major, v.Minor, v.Patch)
}

func parseSemVer(value string) (semVer, error) {
	var zero semVer
	s := strings.TrimSpace(value)
	s = strings.TrimPrefix(s, "v")
	s = strings.TrimPrefix(s, "V")
	parts := strings.Split(s, ".")
	if len(parts) != 3 {
		return zero, fmt.Errorf("geçersiz sürüm: %q", value)
	}
	var nums [3]int
	for i, part := range parts {
		if part == "" {
			return zero, fmt.Errorf("geçersiz sürüm: %q", value)
		}
		for _, c := range part {
			if c < '0' || c > '9' {
				return zero, fmt.Errorf("geçersiz sürüm: %q", value)
			}
		}
		if len(part) > 1 && part[0] == '0' {
			return zero, fmt.Errorf("geçersiz sürüm: %q", value)
		}
		n, err := strconv.Atoi(part)
		if err != nil {
			return zero, fmt.Errorf("geçersiz sürüm: %q", value)
		}
		nums[i] = n
	}
	return semVer{nums[0], nums[1], nums[2]}, nil
}

// compareSemVer: a < b ise -1, eşitse 0, a > b ise 1 döner.
func compareSemVer(a, b semVer) int {
	if a.Major != b.Major {
		if a.Major < b.Major {
			return -1
		}
		return 1
	}
	if a.Minor != b.Minor {
		if a.Minor < b.Minor {
			return -1
		}
		return 1
	}
	if a.Patch != b.Patch {
		if a.Patch < b.Patch {
			return -1
		}
		return 1
	}
	return 0
}

func installRoot() string {
	if root := strings.TrimSpace(os.Getenv("PWFE_ROOT")); root != "" {
		return root
	}
	exe, err := os.Executable()
	if err != nil {
		return "."
	}
	return filepath.Dir(exe)
}

func currentVersion() string {
	raw := strings.TrimSpace(version)
	if raw == "" || raw == "dev" {
		data, err := os.ReadFile(filepath.Join(installRoot(), "version.txt"))
		if err == nil {
			raw = strings.TrimSpace(string(data))
		}
	}
	if v, err := parseSemVer(raw); err == nil {
		return v.String()
	}
	return "dev"
}

func updateRepo() string {
	if repo := strings.TrimSpace(os.Getenv("PWFE_UPDATE_REPO")); repo != "" {
		return repo
	}
	return defaultUpdateRepo
}

func updateAPIURL() string {
	if api := strings.TrimSpace(os.Getenv("PWFE_UPDATE_API")); api != "" {
		return api
	}
	return fmt.Sprintf("https://api.github.com/repos/%s/releases/latest", updateRepo())
}

type gitHubAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
}

type gitHubRelease struct {
	TagName string        `json:"tag_name"`
	Body    string        `json:"body"`
	HTMLURL string        `json:"html_url"`
	Assets  []gitHubAsset `json:"assets"`
}

var releaseCache = struct {
	sync.Mutex
	release   gitHubRelease
	fetchedAt time.Time
}{}

func fetchLatestRelease(ctx context.Context) (gitHubRelease, error) {
	releaseCache.Lock()
	defer releaseCache.Unlock()

	if releaseCache.release.TagName != "" && time.Since(releaseCache.fetchedAt) < updateCheckTTL {
		return releaseCache.release, nil
	}

	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, updateAPIURL(), nil)
	if err != nil {
		return gitHubRelease{}, err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("Cache-Control", "no-cache")
	req.Header.Set("User-Agent", "pwfe/"+currentVersion())

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return gitHubRelease{}, fmt.Errorf("sürüm bilgisi alınamadı: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		return gitHubRelease{}, errNoRelease
	}
	if resp.StatusCode != http.StatusOK {
		return gitHubRelease{}, fmt.Errorf("sürüm bilgisi alınamadı: HTTP %d", resp.StatusCode)
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxReleaseBytes+1))
	if err != nil {
		return gitHubRelease{}, err
	}
	if len(body) > maxReleaseBytes {
		return gitHubRelease{}, errors.New("sürüm bilgisi çok büyük")
	}

	var rel gitHubRelease
	if err := json.Unmarshal(body, &rel); err != nil {
		return gitHubRelease{}, err
	}
	if _, err := parseSemVer(rel.TagName); err != nil {
		return gitHubRelease{}, fmt.Errorf("geçersiz sürüm etiketi: %q", rel.TagName)
	}

	releaseCache.release = rel
	releaseCache.fetchedAt = time.Now()
	return rel, nil
}

func releaseVersion(rel gitHubRelease) string {
	v, _ := parseSemVer(rel.TagName)
	return v.String()
}

func findAsset(rel gitHubRelease, name string) (gitHubAsset, error) {
	for _, asset := range rel.Assets {
		if asset.Name == name && asset.BrowserDownloadURL != "" {
			return asset, nil
		}
	}
	return gitHubAsset{}, fmt.Errorf("release asset bulunamadı: %s", name)
}

func downloadAsset(ctx context.Context, url string, maxBytes int64) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "pwfe/"+currentVersion())

	client := &http.Client{Timeout: 60 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("indirme başarısız: HTTP %d", resp.StatusCode)
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(body)) > maxBytes {
		return nil, errors.New("indirilen dosya beklenenden büyük")
	}
	return body, nil
}

func updatePublicKey() ed25519.PublicKey {
	key, err := base64.StdEncoding.DecodeString(updatePublicKeyB64)
	if err != nil || len(key) != ed25519.PublicKeySize {
		log.Printf("gömülü güncelleme anahtarı geçersiz: %v", err)
		return nil
	}
	return ed25519.PublicKey(key)
}

// verifyBinary, önce sha256 özetini sonra ed25519 imzasını doğrular.
func verifyBinary(binary, checksum, signature []byte, pub ed25519.PublicKey) error {
	fields := strings.Fields(string(checksum))
	if len(fields) == 0 {
		return errors.New("sha256 dosyası boş")
	}
	want, err := hex.DecodeString(fields[0])
	if err != nil || len(want) != sha256.Size {
		return errors.New("geçersiz sha256 özeti")
	}
	got := sha256.Sum256(binary)
	if subtle.ConstantTimeCompare(got[:], want) != 1 {
		return errors.New("sha256 özeti uyuşmuyor")
	}

	sig, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(signature)))
	if err != nil {
		return fmt.Errorf("geçersiz imza kodlaması: %w", err)
	}
	if !ed25519.Verify(pub, binary, sig) {
		return errors.New("ed25519 imzası geçersiz")
	}
	return nil
}

type updateStateData struct {
	Status         string    `json:"status"`
	PendingVersion string    `json:"pendingVersion,omitempty"`
	GoodVersion    string    `json:"goodVersion,omitempty"`
	PrevVersion    string    `json:"prevVersion,omitempty"`
	InstalledAt    time.Time `json:"installedAt,omitempty"`
	UpdatedAt      time.Time `json:"updatedAt,omitempty"`
	Error          string    `json:"error,omitempty"`
}

func updateStatePath() string {
	return filepath.Join(installRoot(), updateStateName)
}

func readUpdateState() updateStateData {
	data, err := os.ReadFile(updateStatePath())
	if err != nil {
		return updateStateData{Status: "idle"}
	}
	var state updateStateData
	if err := json.Unmarshal(data, &state); err != nil || state.Status == "" {
		return updateStateData{Status: "idle"}
	}
	return state
}

func writeUpdateState(state updateStateData) {
	state.UpdatedAt = time.Now()
	data, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return
	}
	path := updateStatePath()
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0644); err != nil {
		log.Printf("güncelleme durumu yazılamadı: %v", err)
		return
	}
	if err := os.Rename(tmp, path); err != nil {
		log.Printf("güncelleme durumu taşınamadı: %v", err)
		_ = os.Remove(tmp)
	}
}

func copyFile(source, destination string, mode os.FileMode) error {
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()

	output, err := os.OpenFile(destination+".tmp", os.O_CREATE|os.O_TRUNC|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	if _, err := io.Copy(output, input); err != nil {
		_ = output.Close()
		_ = os.Remove(destination + ".tmp")
		return err
	}
	if err := output.Close(); err != nil {
		_ = os.Remove(destination + ".tmp")
		return err
	}
	if err := os.Chmod(destination+".tmp", mode); err != nil {
		_ = os.Remove(destination + ".tmp")
		return err
	}
	return os.Rename(destination+".tmp", destination)
}

func writeExecutable(path string, data []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0755); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0755); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, path)
}

func writeVersionFile(path, value string) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(value+"\n"), 0644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func currentExecutablePath() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	if resolved, err := filepath.EvalSymlinks(exe); err == nil {
		return resolved, nil
	}
	return exe, nil
}

// installRelease, indirilen doğrulanmış binary'yi atomik olarak kurar.
func installRelease(ctx context.Context, rel gitHubRelease, current string) error {
	latest := releaseVersion(rel)
	bin, err := findAsset(rel, binaryAssetName)
	if err != nil {
		return err
	}
	sum, err := findAsset(rel, binaryAssetName+".sha256")
	if err != nil {
		return err
	}
	sig, err := findAsset(rel, binaryAssetName+".sig")
	if err != nil {
		return err
	}

	binary, err := downloadAsset(ctx, bin.BrowserDownloadURL, maxAssetBytes)
	if err != nil {
		return fmt.Errorf("binary indirilemedi: %w", err)
	}
	checksum, err := downloadAsset(ctx, sum.BrowserDownloadURL, 16<<10)
	if err != nil {
		return fmt.Errorf("sha256 indirilemedi: %w", err)
	}
	signature, err := downloadAsset(ctx, sig.BrowserDownloadURL, 16<<10)
	if err != nil {
		return fmt.Errorf("imza indirilemedi: %w", err)
	}
	if err := verifyBinary(binary, checksum, signature, updatePublicKey()); err != nil {
		return fmt.Errorf("binary doğrulanamadı: %w", err)
	}

	exe, err := currentExecutablePath()
	if err != nil {
		return err
	}
	dir := filepath.Dir(exe)
	// Yalnızca tek bir önceki sürüm tutulur.
	if err := copyFile(exe, filepath.Join(dir, "pwfe.prev"), 0755); err != nil {
		return fmt.Errorf("yedek kopyalanamadı: %w", err)
	}
	newPath := filepath.Join(dir, "pwfe.new")
	if err := writeExecutable(newPath, binary); err != nil {
		_ = os.Remove(newPath)
		return fmt.Errorf("yeni binary yazılamadı: %w", err)
	}
	if err := os.Rename(newPath, exe); err != nil {
		_ = os.Remove(newPath)
		return fmt.Errorf("yeni binary kurulamadı: %w", err)
	}
	if err := writeVersionFile(filepath.Join(installRoot(), "version.txt"), latest); err != nil {
		return fmt.Errorf("version.txt yazılamadı: %w", err)
	}

	writeUpdateState(updateStateData{
		Status:         "pending",
		PendingVersion: latest,
		GoodVersion:    current,
		PrevVersion:    current,
		InstalledAt:    time.Now(),
	})
	return nil
}

func restartService() {
	go func() {
		// Yanıtın istemciye ulaşması için kısa bir gecikme.
		time.Sleep(500 * time.Millisecond)
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()

		cmd := exec.CommandContext(ctx, "systemctl", "--user", "restart", "pwfe.service")
		if output, err := cmd.CombinedOutput(); err != nil {
			log.Printf("systemctl --user restart başarısız: %v: %s", err, strings.TrimSpace(string(output)))
			cmd = exec.CommandContext(ctx, "systemctl", "restart", "pwfe.service")
			if output, err := cmd.CombinedOutput(); err != nil {
				log.Printf("systemctl restart başarısız: %v: %s", err, strings.TrimSpace(string(output)))
			}
		}
	}()
}

func probeHealth(port int, expectedVersion string) error {
	client := &http.Client{Timeout: 3 * time.Second}
	resp, err := client.Get(fmt.Sprintf("http://127.0.0.1:%d/health", port))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	var result struct {
		OK      bool   `json:"ok"`
		Version string `json:"version"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&result); err != nil {
		return err
	}
	if !result.OK {
		return errors.New("health yanıtı ok=false")
	}
	if expectedVersion != "" && result.Version != expectedVersion {
		return fmt.Errorf("beklenen sürüm %s, health sürümü %s", expectedVersion, result.Version)
	}
	return nil
}

func rollbackUpdate(state updateStateData) {
	prevVersion := state.PrevVersion
	if prevVersion == "" {
		prevVersion = state.GoodVersion
	}
	if _, err := parseSemVer(prevVersion); err != nil {
		log.Printf("geri alınacak sürüm geçersiz: %q", prevVersion)
		writeUpdateState(updateStateData{Status: "error", Error: "geri alınacak sürüm geçersiz"})
		return
	}
	exe, err := currentExecutablePath()
	if err != nil {
		log.Printf("geri alma için executable bulunamadı: %v", err)
		writeUpdateState(updateStateData{Status: "error", GoodVersion: prevVersion, Error: err.Error()})
		return
	}
	dir := filepath.Dir(exe)
	backup, err := os.ReadFile(filepath.Join(dir, "pwfe.prev"))
	if err != nil {
		log.Printf("geri alma yedeği okunamadı: %v", err)
		writeUpdateState(updateStateData{Status: "error", GoodVersion: prevVersion, Error: err.Error()})
		return
	}
	newPath := filepath.Join(dir, "pwfe.new")
	if err := writeExecutable(newPath, backup); err != nil {
		log.Printf("geri alma binary'si yazılamadı: %v", err)
		return
	}
	if err := os.Rename(newPath, exe); err != nil {
		_ = os.Remove(newPath)
		log.Printf("geri alma binary'si kurulamadı: %v", err)
		return
	}
	if err := writeVersionFile(filepath.Join(installRoot(), "version.txt"), prevVersion); err != nil {
		log.Printf("geri alma sürümü yazılamadı: %v", err)
		return
	}
	// pwfe.prev korunur: geri yüklenen binary'nin kaynağıdır.
	// healthy durumuna geçiş, 5 günlük yedek temizliğinin bu andan itibaren
	// sayılmasını sağlar.
	writeUpdateState(updateStateData{
		Status:      "healthy",
		GoodVersion: prevVersion,
		PrevVersion: prevVersion,
		InstalledAt: time.Now(),
	})
	restartService()
}

// initUpdateState, servis açılmadan önce bekleyen bir güncellemenin durumunu kontrol eder.
func initUpdateState() {
	state := readUpdateState()
	if state.Status == "pending" {
		if currentVersion() != state.PendingVersion {
			log.Printf("Bekleyen sürüm %s, çalışan sürüm %s; geri alınıyor", state.PendingVersion, currentVersion())
			rollbackUpdate(state)
			return
		}
	} else if state.Status == "rolled_back" && currentVersion() == state.GoodVersion {
		// Eski durum dosyalarında geri alma saati yoksa temizlik sayacını başlat.
		if state.InstalledAt.IsZero() {
			state.InstalledAt = time.Now()
		}
		state.Status = "healthy"
		writeUpdateState(state)
	}
	cleanupOldBackup()
}

func monitorPendingUpdate(port int) {
	time.Sleep(2 * time.Second)
	state := readUpdateState()
	if state.Status != "pending" {
		return
	}
	successes, failures := 0, 0
	for successes < healthChecksRequired {
		if err := probeHealth(port, state.PendingVersion); err != nil {
			failures++
			log.Printf("güncelleme sağlık kontrolü başarısız (%d/%d): %v", failures, healthFailuresToRollback, err)
			if failures >= healthFailuresToRollback {
				log.Println("üst üste başarısız sağlık kontrolü; geri alınıyor")
				rollbackUpdate(state)
				return
			}
		} else {
			failures = 0
			successes++
		}
		time.Sleep(healthCheckInterval)
	}
	state.Status = "healthy"
	state.PendingVersion = ""
	writeUpdateState(state)
}

func cleanupOldBackup() {
	state := readUpdateState()
	if state.Status != "healthy" || state.PrevVersion == "" || state.InstalledAt.IsZero() {
		return
	}
	if time.Since(state.InstalledAt) < backupCleanupAfter {
		return
	}
	exe, err := currentExecutablePath()
	if err != nil {
		return
	}
	if err := os.Remove(filepath.Join(filepath.Dir(exe), "pwfe.prev")); err != nil && !os.IsNotExist(err) {
		log.Printf("eski yedek silinemedi: %v", err)
		return
	}
	state.PrevVersion = ""
	writeUpdateState(state)
}

func runUpdateMaintenance(port int) {
	go monitorPendingUpdate(port)
	ticker := time.NewTicker(maintenanceInterval)
	defer ticker.Stop()
	for range ticker.C {
		cleanupOldBackup()
	}
}

func updatePasswordPath() string {
	if path := strings.TrimSpace(os.Getenv("PWFE_UPDATE_PASSWORD_FILE")); path != "" {
		return path
	}
	return filepath.Join(configDir, "update.passwd")
}

func hashUpdatePassword(saltHex, password string) string {
	sum := sha256.Sum256([]byte(saltHex + password))
	return hex.EncodeToString(sum[:])
}

func writeUpdatePassword(password string) error {
	if password == "" {
		return errors.New("şifre boş olamaz")
	}

	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return err
	}
	saltHex := hex.EncodeToString(salt)
	data := saltHex + ":" + hashUpdatePassword(saltHex, password) + "\n"

	path := updatePasswordPath()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		return err
	}

	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(data), 0600); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0600); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, path)
}

func verifyUpdatePassword(password string) (bool, error) {
	data, err := os.ReadFile(updatePasswordPath())
	if err != nil {
		if os.IsNotExist(err) {
			return false, errPasswordNotConfigured
		}
		return false, err
	}

	parts := strings.SplitN(strings.TrimSpace(string(data)), ":", 2)
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return false, errors.New("geçersiz şifre dosyası")
	}

	expected := hashUpdatePassword(parts[0], password)
	return subtle.ConstantTimeCompare([]byte(expected), []byte(parts[1])) == 1, nil
}

const passwordAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"

func generateUpdatePassword(length int) (string, error) {
	if length <= 0 {
		return "", errors.New("geçersiz şifre uzunluğu")
	}

	alphabetLen := len(passwordAlphabet)
	limit := 256 - (256 % alphabetLen)
	out := make([]byte, 0, length)
	buf := make([]byte, length*2)

	for len(out) < length {
		if _, err := rand.Read(buf); err != nil {
			return "", err
		}
		for _, value := range buf {
			if int(value) >= limit {
				continue
			}
			out = append(out, passwordAlphabet[int(value)%alphabetLen])
			if len(out) == length {
				break
			}
		}
	}
	return string(out), nil
}

type updateAttempt struct {
	count int
	first time.Time
}

var updateAttempts = struct {
	sync.Mutex
	items map[string]*updateAttempt
}{items: make(map[string]*updateAttempt)}

func updateAttemptAllowed(ip string) bool {
	updateAttempts.Lock()
	defer updateAttempts.Unlock()

	item, ok := updateAttempts.items[ip]
	if !ok {
		return true
	}
	if time.Since(item.first) > updateAttemptWindow {
		delete(updateAttempts.items, ip)
		return true
	}
	return item.count < maxUpdateAttempts
}

func recordUpdateFailure(ip string) {
	updateAttempts.Lock()
	defer updateAttempts.Unlock()

	item, ok := updateAttempts.items[ip]
	if !ok || time.Since(item.first) > updateAttemptWindow {
		updateAttempts.items[ip] = &updateAttempt{count: 1, first: time.Now()}
		return
	}
	item.count++
}

func clearUpdateFailures(ip string) {
	updateAttempts.Lock()
	defer updateAttempts.Unlock()
	delete(updateAttempts.items, ip)
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err == nil {
		return host
	}
	return r.RemoteAddr
}

type updateStatus struct {
	Stage   string `json:"stage"`
	Version string `json:"version,omitempty"`
	Message string `json:"message,omitempty"`
	Error   string `json:"error,omitempty"`
	Time    string `json:"time,omitempty"`
}

func readUpdateStatus() updateStatus {
	data, err := os.ReadFile(filepath.Join(installRoot(), "update.state"))
	if err != nil {
		return updateStatus{Stage: "idle"}
	}
	var status updateStatus
	if err := json.Unmarshal(data, &status); err != nil || status.Stage == "" {
		return updateStatus{Stage: "idle"}
	}
	return status
}

func writeUpdateStatusFile(status updateStatus) {
	data, err := json.MarshalIndent(status, "", "  ")
	if err != nil {
		return
	}
	path := filepath.Join(installRoot(), "update.state")
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0644); err != nil {
		return
	}
	_ = os.Rename(tmp, path)
}

func writeJSON(w http.ResponseWriter, status int, value interface{}) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}

func writeJSONError(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, map[string]string{
		"code":  code,
		"error": message,
	})
}

func handleVersion(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSONError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Sadece GET destekleniyor")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"version": currentVersion()})
}

func truncateNotes(body string) string {
	runes := []rune(strings.TrimSpace(body))
	if len(runes) > maxNoteRunes {
		return string(runes[:maxNoteRunes]) + "..."
	}
	return string(runes)
}

func handleUpdateCheck(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSONError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Sadece GET destekleniyor")
		return
	}

	rel, err := fetchLatestRelease(r.Context())
	if err != nil && !errors.Is(err, errNoRelease) {
		writeJSONError(w, http.StatusBadGateway, "check_failed", err.Error())
		return
	}

	current := currentVersion()
	latest := current
	if err == nil {
		latest = releaseVersion(rel)
	}
	available := compareSemVer(mustSemVer(latest), mustSemVer(current)) > 0

	writeJSON(w, http.StatusOK, map[string]interface{}{
		"current":   current,
		"latest":    latest,
		"available": available,
		"notes":     truncateNotes(rel.Body),
		"html_url":  rel.HTMLURL,
	})
}

func mustSemVer(value string) semVer {
	v, err := parseSemVer(value)
	if err != nil {
		return semVer{}
	}
	return v
}

func handleUpdateStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSONError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Sadece GET destekleniyor")
		return
	}

	status := readUpdateStatus()
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"current": currentVersion(),
		"stage":   status.Stage,
		"version": status.Version,
		"message": status.Message,
		"error":   status.Error,
		"time":    status.Time,
	})
}

var updateApplyMu sync.Mutex

func handleUpdateApply(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSONError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Sadece POST destekleniyor")
		return
	}

	ip := clientIP(r)
	if !updateAttemptAllowed(ip) {
		writeJSONError(w, http.StatusTooManyRequests, "rate_limited", "Çok fazla hatalı deneme. 5 dakika sonra tekrar deneyin.")
		return
	}

	ok, err := verifyUpdatePassword(r.Header.Get(updatePasswordHeader))
	if err != nil {
		if errors.Is(err, errPasswordNotConfigured) {
			writeJSONError(w, http.StatusServiceUnavailable, "not_configured", "Güncelleme şifresi belirlenmemiş. Sunucuda 'sudo pwfe --set-update-password' çalıştırın.")
			return
		}
		writeJSONError(w, http.StatusInternalServerError, "password_error", err.Error())
		return
	}
	if !ok {
		recordUpdateFailure(ip)
		writeJSONError(w, http.StatusForbidden, "wrong_password", "Güncelleme şifresi yanlış.")
		return
	}
	clearUpdateFailures(ip)

	updateApplyMu.Lock()
	defer updateApplyMu.Unlock()

	current := currentVersion()
	rel, err := fetchLatestRelease(r.Context())
	if errors.Is(err, errNoRelease) {
		writeJSONError(w, http.StatusConflict, "no_update", "Henüz release yayınlanmadı.")
		return
	}
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, "check_failed", err.Error())
		return
	}
	latest := releaseVersion(rel)
	if compareSemVer(mustSemVer(latest), mustSemVer(current)) <= 0 {
		writeJSONError(w, http.StatusConflict, "no_update", "Sistem zaten güncel.")
		return
	}

	writeUpdateStatusFile(updateStatus{
		Stage:   "downloading",
		Version: latest,
		Message: "Güncelleme indiriliyor ve doğrulanıyor",
		Time:    time.Now().Format(time.RFC3339),
	})

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	if err := installRelease(ctx, rel, current); err != nil {
		writeUpdateStatusFile(updateStatus{
			Stage:   "error",
			Version: latest,
			Message: "Güncelleme başarısız",
			Error:   err.Error(),
			Time:    time.Now().Format(time.RFC3339),
		})
		writeJSONError(w, http.StatusInternalServerError, "install_failed", err.Error())
		return
	}

	writeUpdateStatusFile(updateStatus{
		Stage:   "restarting",
		Version: latest,
		Message: "Servis yeniden başlatılıyor",
		Time:    time.Now().Format(time.RFC3339),
	})
	restartService()

	log.Printf("Güncelleme kuruldu: %s -> %s", current, latest)
	writeJSON(w, http.StatusAccepted, map[string]interface{}{
		"status":  "started",
		"current": current,
		"latest":  latest,
	})
}
