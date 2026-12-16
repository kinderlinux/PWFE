package main

import (
	"embed"
	"encoding/json"
	"flag"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

type Config struct {
	Port        int      `json:"port"`
	Directories []string `json:"directories"`
}

var configDir string
var configFile string
var currentConfig Config

func initConfigPath() {
	if env := strings.TrimSpace(os.Getenv("PWFE_CONFIG")); env != "" {
		configFile = env
		configDir = filepath.Dir(env)
		_ = os.MkdirAll(configDir, 0755)
		return
	}

	home, err := os.UserHomeDir()
	if err != nil {
		home = "."
	}

	if runtime.GOOS == "windows" {
		appData := os.Getenv("APPDATA")
		if appData == "" {
			appData = filepath.Join(home, "AppData", "Roaming")
		}
		configDir = filepath.Join(appData, "pwfe")
	} else if os.Geteuid() == 0 {
		// Sistem servisi olarak çalışırken kullanıcı oturumundan bağımsız,
		// öngörülebilir bir konum kullan.
		configDir = "/etc/pwfe"
	} else {
		configDir = filepath.Join(home, ".config", "pwfe")
	}

	_ = os.MkdirAll(configDir, 0755)
	configFile = filepath.Join(configDir, "config.json")
}

func loadConfig() {
	initConfigPath()
	file, err := os.ReadFile(configFile)
	if err != nil {
		currentConfig = Config{
			Port:        7933,
			Directories: []string{},
		}
		saveConfig()
		return
	}
	json.Unmarshal(file, &currentConfig)
	if currentConfig.Port == 0 {
		currentConfig.Port = 7933
	}
	if currentConfig.Directories == nil {
		currentConfig.Directories = []string{}
	}
}

func saveConfig() {
	if configFile == "" {
		initConfigPath()
	}
	if currentConfig.Directories == nil {
		currentConfig.Directories = []string{}
	}
	data, err := json.MarshalIndent(currentConfig, "", "  ")
	if err != nil {
		log.Println("Error marshalling config:", err)
		return
	}
	_ = os.MkdirAll(filepath.Dir(configFile), 0755)
	os.WriteFile(configFile, data, 0644)
}

func isAllowedPath(targetPath string) bool {
	absTarget, err := filepath.Abs(targetPath)
	if err != nil {
		return false
	}
	absTargetClean := filepath.Clean(absTarget)

	for _, dir := range currentConfig.Directories {
		absDir, err := filepath.Abs(dir)
		if err != nil {
			continue
		}
		absDirClean := filepath.Clean(absDir)

		targetCmp := absTargetClean
		dirCmp := absDirClean
		if runtime.GOOS == "windows" {
			targetCmp = strings.ToLower(targetCmp)
			dirCmp = strings.ToLower(dirCmp)
		}

		rel, err := filepath.Rel(dirCmp, targetCmp)
		if err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
			return true
		}
	}
	return false
}

func handleGetConfig(w http.ResponseWriter, r *http.Request) {
	if currentConfig.Directories == nil {
		currentConfig.Directories = []string{}
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(currentConfig)
}

func handleSaveConfig(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var newCfg Config
	if err := json.NewDecoder(r.Body).Decode(&newCfg); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	currentConfig.Directories = newCfg.Directories
	if currentConfig.Directories == nil {
		currentConfig.Directories = []string{}
	}
	if newCfg.Port != 0 {
		currentConfig.Port = newCfg.Port
	}
	saveConfig()
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(currentConfig)
}

func cleanListPath(p string) string {
	p = strings.TrimSpace(p)
	if p == "" {
		return ""
	}
	p = strings.ReplaceAll(p, "\\", "/")
	cleaned := filepath.ToSlash(filepath.Clean(filepath.FromSlash(p)))
	// filepath.Clean("." ) -> "."
	return cleaned
}

func isPathWithin(parent, child string) bool {
	parent = cleanListPath(parent)
	child = cleanListPath(child)
	if parent == "" || child == "" {
		return false
	}
	pCmp, cCmp := parent, child
	if runtime.GOOS == "windows" {
		pCmp = strings.ToLower(pCmp)
		cCmp = strings.ToLower(cCmp)
	}
	if pCmp == cCmp {
		return true
	}
	prefix := pCmp
	if !strings.HasSuffix(prefix, "/") {
		prefix += "/"
	}
	return strings.HasPrefix(cCmp, prefix)
}

func virtualSharedChildren(dirPath string) ([]map[string]interface{}, bool) {
	base := cleanListPath(dirPath)
	if base == "" || base == "." {
		return nil, false
	}
	seen := map[string]bool{}
	var items []map[string]interface{}
	for _, d := range currentConfig.Directories {
		sd := cleanListPath(d)
		if sd == "" || sd == "." {
			continue
		}
		baseCmp, sdCmp := base, sd
		if runtime.GOOS == "windows" {
			baseCmp = strings.ToLower(baseCmp)
			sdCmp = strings.ToLower(sdCmp)
		}
		prefix := baseCmp
		if !strings.HasSuffix(prefix, "/") {
			prefix += "/"
		}
		if !strings.HasPrefix(sdCmp, prefix) {
			continue
		}
		rest := sd[len(prefix):]
		if rest == "" {
			continue
		}
		seg := strings.SplitN(rest, "/", 2)[0]
		if seg == "" {
			continue
		}
		childPath := base
		if !strings.HasSuffix(childPath, "/") {
			childPath += "/"
		}
		childPath += seg
		key := childPath
		if runtime.GOOS == "windows" {
			key = strings.ToLower(key)
		}
		if seen[key] {
			continue
		}
		seen[key] = true
		info, err := os.Stat(filepath.FromSlash(childPath))
		modTime := ""
		if err == nil {
			modTime = info.ModTime().Format(time.RFC3339)
		}
		items = append(items, map[string]interface{}{
			"name":    seg,
			"path":    childPath,
			"size":    int64(0),
			"modTime": modTime,
			"isDir":   true,
			"ext":     "Folder",
		})
	}
	if len(items) == 0 {
		return nil, false
	}
	sort.Slice(items, func(i, j int) bool {
		return strings.ToLower(items[i]["name"].(string)) < strings.ToLower(items[j]["name"].(string))
	})
	return items, true
}

func handleListFiles(w http.ResponseWriter, r *http.Request) {
	dirPath := r.URL.Query().Get("dir")

	if currentConfig.Directories == nil {
		currentConfig.Directories = []string{}
	}

	if dirPath == "" {
		var items []map[string]interface{}
		for _, d := range currentConfig.Directories {
			info, err := os.Stat(d)
			var modTime string = ""
			if err == nil {
				modTime = info.ModTime().Format(time.RFC3339)
			}
			items = append(items, map[string]interface{}{
				"name":    filepath.Base(d),
				"path":    d,
				"size":    int64(0),
				"modTime": modTime,
				"isDir":   true,
				"ext":     "Folder",
			})
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(items)
		return
	}

	decodedPath := dirPath

	if !isAllowedPath(decodedPath) {
		if items, ok := virtualSharedChildren(decodedPath); ok {
			w.Header().Set("Content-Type", "application/json")
			json.NewEncoder(w).Encode(items)
			return
		}
		http.Error(w, "Access denied: Path not in allowed list", http.StatusForbidden)
		return
	}

	entries, err := os.ReadDir(decodedPath)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	var items []map[string]interface{}
	for _, entry := range entries {
		info, err := entry.Info()
		if err != nil {
			continue
		}
		fullPath := filepath.Join(decodedPath, entry.Name())
		ext := ""
		if entry.IsDir() {
			ext = "Folder"
		} else {
			ext = strings.TrimPrefix(filepath.Ext(entry.Name()), ".")
			if ext == "" {
				ext = "File"
			}
		}

		items = append(items, map[string]interface{}{
			"name":    entry.Name(),
			"path":    fullPath,
			"size":    info.Size(),
			"modTime": info.ModTime().Format(time.RFC3339),
			"isDir":   entry.IsDir(),
			"ext":     strings.ToUpper(ext),
		})
	}

	sort.Slice(items, func(i, j int) bool {
		iIsDir := items[i]["isDir"].(bool)
		jIsDir := items[j]["isDir"].(bool)
		if iIsDir != jIsDir {
			return iIsDir
		}
		iName := items[i]["name"].(string)
		jName := items[j]["name"].(string)
		return strings.ToLower(iName) < strings.ToLower(jName)
	})

	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(items)
}

func handleDownload(w http.ResponseWriter, r *http.Request) {
	filePath := r.URL.Query().Get("path")
	decodedPath := filePath

	if !isAllowedPath(decodedPath) {
		http.Error(w, "Access denied", http.StatusForbidden)
		return
	}

	info, err := os.Stat(decodedPath)
	if err != nil || info.IsDir() {
		http.Error(w, "File not found", http.StatusNotFound)
		return
	}

	w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=\"%s\"", filepath.Base(decodedPath)))
	http.ServeFile(w, r, decodedPath)
}

func handlePreview(w http.ResponseWriter, r *http.Request) {
	filePath := r.URL.Query().Get("path")
	decodedPath := filePath

	if !isAllowedPath(decodedPath) {
		http.Error(w, "Access denied", http.StatusForbidden)
		return
	}

	info, err := os.Stat(decodedPath)
	if err != nil || info.IsDir() {
		http.Error(w, "File not found", http.StatusNotFound)
		return
	}

	http.ServeFile(w, r, decodedPath)
}

//go:embed static/*
var embeddedStatic embed.FS

func main() {
	showVersion := flag.Bool("version", false, "Sürümü yazdır ve çık")
	flag.Parse()

	if *showVersion {
		fmt.Println(currentVersion())
		return
	}

	loadConfig()

	staticContent, err := fs.Sub(embeddedStatic, "static")
	if err != nil {
		log.Fatal("static içerik yüklenemedi:", err)
	}
	http.Handle("/", http.FileServer(http.FS(staticContent)))

	http.HandleFunc("/health", handleHealth)
	http.HandleFunc("/api/config", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			handleGetConfig(w, r)
		} else if r.Method == http.MethodPost {
			handleSaveConfig(w, r)
		}
	})
	http.HandleFunc("/api/files", handleListFiles)
	http.HandleFunc("/api/download", handleDownload)
	http.HandleFunc("/api/preview", handlePreview)
	http.HandleFunc("/api/version", handleVersion)
	http.HandleFunc("/api/update/check", handleUpdateCheck)
	http.HandleFunc("/api/update/apply", handleUpdateApply)
	http.HandleFunc("/api/update/status", handleUpdateStatus)

	// Servis açılmadan önce pending durumunu doğrula; gerekirse geri al.
	initUpdateState()
	go runUpdateMaintenance(currentConfig.Port)

	addr := fmt.Sprintf("0.0.0.0:%d", currentConfig.Port)
	log.Printf("PWFE başlatıldı. Port: %d, Sürüm: %s", currentConfig.Port, currentVersion())
	log.Fatal(http.ListenAndServe(addr, nil))
}

func handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSONError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Sadece GET destekleniyor")
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"ok":      true,
		"version": currentVersion(),
	})
}
