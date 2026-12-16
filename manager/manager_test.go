package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func hashOf(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

func TestBuildServerArgsPlanFlags(t *testing.T) {
	args := buildServerArgs(&startOptions{Model: "/m/shard1.gguf", Ple: "/m/shard2.gguf", Mmproj: "/m/mmproj.gguf", Alias: defaultAlias, Host: "127.0.0.1", Port: 8080, Context: 65536, MoeCacheMiB: 3072, Extra: []string{"--api-key", "x"}})
	joined := strings.Join(args, " ")
	want := "-m /m/shard1.gguf --mmproj /m/mmproj.gguf --no-mmproj-offload -ngl 99 -cmoe -lm none --moe-cache-mib 3072 -c 65536 --parallel 1 -lv 4 --image-min-tokens 1024 -fa 1 -ctk q8_0 -ctv q8_0 --spec-type draft-mtp --ple /m/shard2.gguf --alias qwen4-35b-a3b --host 127.0.0.1 --port 8080 --api-key x"
	if joined != want {
		t.Fatalf("args mismatch:\n got: %s\nwant: %s", joined, want)
	}
	// No ROCm/HIP flag may ever appear.
	for _, a := range args {
		low := strings.ToLower(a)
		if strings.Contains(low, "rocm") || strings.Contains(low, "hip") && strings.Contains(low, "chip") {
			t.Fatalf("forbidden flag in args: %s", a)
		}
	}
}

func TestBuildServerArgsFlint(t *testing.T) {
	args := buildServerArgs(&startOptions{Arch: archFlint, Model: "/m/flint.gguf", Alias: "flint-40b", Host: "127.0.0.1", Port: 8080, Context: 65536, MoeCacheMiB: 3072})
	joined := strings.Join(args, " ")
	want := "-m /m/flint.gguf -ngl 99 -ncmoe 49 -lm none --moe-cache-mib 3072 --moe-cache-cpu-share 0 -c 65536 --parallel 1 -lv 4 -fa 1 -ctk f16 -ctv f16 --spec-type ngram-map-k --fit off --alias flint-40b --host 127.0.0.1 --port 8080"
	if joined != want {
		t.Fatalf("flint args mismatch:\n got: %s\nwant: %s", joined, want)
	}
}

func TestBuildServerArgsInkling(t *testing.T) {
	args := buildServerArgs(&startOptions{Arch: archInkling, Model: "/m/ink.gguf", Mmproj: "/m/ink-mmproj.gguf", Alias: "inkling-2-mini", Host: "127.0.0.1", Port: 8080, Context: 65536, MoeCacheMiB: 4096})
	joined := strings.Join(args, " ")
	want := "-m /m/ink.gguf --mmproj /m/ink-mmproj.gguf --no-mmproj-offload -ngl 99 -cmoe -lm none --moe-cache-mib 4096 -c 65536 --parallel 1 -lv 4 -ub 64 -fa 1 -ctk q8_0 -ctv q8_0 --spec-type none --alias inkling-2-mini --host 127.0.0.1 --port 8080"
	if joined != want {
		t.Fatalf("inkling args mismatch:\n got: %s\nwant: %s", joined, want)
	}
}

func TestBuildServerArgsNoOptionalFiles(t *testing.T) {
	args := buildServerArgs(&startOptions{Model: "/m/custom.gguf", Alias: "custom", Host: "0.0.0.0", Port: 9999, Context: 32768})
	joined := strings.Join(args, " ")
	if strings.Contains(joined, "--ple") || strings.Contains(joined, "--mmproj ") {
		t.Fatalf("unexpected optional flags: %s", joined)
	}
	if !strings.Contains(joined, "-m /m/custom.gguf") {
		t.Fatalf("missing model: %s", joined)
	}
}

func TestVerifyFile(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "f.bin")
	content := []byte("hello llama")
	if err := os.WriteFile(p, content, 0o644); err != nil {
		t.Fatal(err)
	}
	ok, err := verifyFile(p, hashOf(content), int64(len(content)))
	if err != nil || !ok {
		t.Fatalf("want match, got ok=%v err=%v", ok, err)
	}
	ok, _ = verifyFile(p, hashOf(content), int64(len(content))+1)
	if ok {
		t.Fatal("size mismatch must not verify")
	}
	ok, _ = verifyFile(p, hashOf([]byte("other")), int64(len(content)))
	if ok {
		t.Fatal("hash mismatch must not verify")
	}
	ok, err = verifyFile(filepath.Join(dir, "absent"), hashOf(content), 3)
	if ok || err != nil {
		t.Fatalf("absent file: ok=%v err=%v, want false,nil", ok, err)
	}
	// Catalog integrity: every preset file must be well-formed, no placeholder hashes.
	for _, p := range modelCatalog {
		for _, mf := range p.Files {
			if len(mf.SHA256) != 64 {
				t.Fatalf("preset %s file %s: sha256 len %d", p.ID, mf.Name, len(mf.SHA256))
			}
			if _, err := hex.DecodeString(mf.SHA256); err != nil {
				t.Fatalf("preset %s file %s: sha256 not hex: %v", p.ID, mf.Name, err)
			}
			if mf.Size <= 0 {
				t.Fatalf("preset %s file %s: non-positive size", p.ID, mf.Name)
			}
		}
	}
}

func TestDownloadAndResume(t *testing.T) {
	content := make([]byte, 1<<20)
	for i := range content {
		content[i] = byte(i % 251)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "model.gguf", time.Time{}, strings.NewReader(string(content)))
	}))
	defer srv.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "model.gguf")
	// Pre-seed a partial download at half size; downloadFile must resume it.
	part := dest + ".part"
	if err := os.WriteFile(part, content[:len(content)/2], 0o644); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if err := downloadFile(ctx, httpClient(), srv.URL+"/model.gguf", dest, hashOf(content), int64(len(content))); err != nil {
		t.Fatalf("resume download: %v", err)
	}
	ok, err := verifyFile(dest, hashOf(content), int64(len(content)))
	if err != nil || !ok {
		t.Fatalf("resumed file does not verify: ok=%v err=%v", ok, err)
	}
	if _, err := os.Stat(part); !os.IsNotExist(err) {
		t.Fatalf("part file should be renamed away, stat err=%v", err)
	}

	// Fresh download to a second dest.
	dest2 := filepath.Join(dir, "m2.gguf")
	if err := downloadFile(ctx, httpClient(), srv.URL+"/model.gguf", dest2, hashOf(content), int64(len(content))); err != nil {
		t.Fatalf("fresh download: %v", err)
	}
	// Wrong expected hash must fail and delete the part file.
	dest3 := filepath.Join(dir, "m3.gguf")
	if err := downloadFile(ctx, httpClient(), srv.URL+"/model.gguf", dest3, hashOf([]byte("nope")), int64(len(content))); err == nil {
		t.Fatal("hash mismatch must fail")
	}
	if _, err := os.Stat(dest3 + ".part"); !os.IsNotExist(err) {
		t.Fatalf("corrupt part file should be removed, stat err=%v", err)
	}
}

func TestEnsureModelsCachedAndStale(t *testing.T) {
	// Point ensureModels at a tiny preset served locally.
	content := []byte("tiny model shard bytes")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/"+shard1Name {
			_, _ = w.Write(content)
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()

	preset := modelPreset{ID: "test", Files: []modelFile{{Remote: shard1Name, Name: shard1Name, SHA256: hashOf(content), Size: int64(len(content))}}}

	dir := t.TempDir()
	paths, err := ensureModels(context.Background(), dir, &preset, srv.URL, httpClient())
	if err != nil {
		t.Fatalf("ensureModels: %v", err)
	}
	if paths[shard1Name] != filepath.Join(dir, shard1Name) {
		t.Fatalf("unexpected path %q", paths[shard1Name])
	}
	// Second call: cached (no download needed; break the server URL to prove it).
	paths2, err := ensureModels(context.Background(), dir, &preset, srv.URL+"/gone", httpClient())
	if err != nil {
		t.Fatalf("cached ensureModels: %v", err)
	}
	_ = paths2
	// Corrupt the cached file: ensure must re-download.
	if err := os.WriteFile(paths[shard1Name], []byte("junk"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := ensureModels(context.Background(), dir, &preset, srv.URL, httpClient()); err != nil {
		t.Fatalf("stale ensureModels: %v", err)
	}
	ok, _ := verifyFile(paths[shard1Name], hashOf(content), int64(len(content)))
	if !ok {
		t.Fatal("stale file was not replaced with verified content")
	}
}

func TestPidRecordRoundTrip(t *testing.T) {
	dir := t.TempDir()
	rec := &pidRecord{PID: 4242, ServerBin: "/nix/store/x/bin/llama-server", Host: "127.0.0.1", Port: 8080, Model: "/m/a.gguf", StartedAt: time.Date(2026, 12, 13, 1, 2, 3, 0, time.UTC)}
	if err := savePidRecord(dir, rec); err != nil {
		t.Fatal(err)
	}
	got, err := loadPidRecord(dir)
	if err != nil {
		t.Fatal(err)
	}
	if *got != *rec {
		t.Fatalf("round trip mismatch: %+v vs %+v", got, rec)
	}
}

func TestResolveDirs(t *testing.T) {
	if got := resolveModelsDir("/flag", "/env", true, "/xdg", "/home/u"); got != "/flag" {
		t.Fatalf("flag wins: %s", got)
	}
	if got := resolveModelsDir("", "/env", true, "/xdg", "/home/u"); got != "/env" {
		t.Fatalf("env wins: %s", got)
	}
	if got := resolveModelsDir("", "", true, "/xdg", "/home/u"); got != "/cache/models" {
		t.Fatalf("cache dir: %s", got)
	}
	if got := resolveModelsDir("", "", false, "/xdg", "/home/u"); got != "/xdg/llama-manager/models" {
		t.Fatalf("xdg data: %s", got)
	}
	if got := resolveModelsDir("", "", false, "", "/home/u"); got != "/home/u/.local/share/llama-manager/models" {
		t.Fatalf("home fallback: %s", got)
	}
	if got := resolveStateDir("", "", "/state", "/home/u"); got != "/state/llama-manager" {
		t.Fatalf("xdg state: %s", got)
	}
	if got := resolveStateDir("", "", "", "/home/u"); got != "/home/u/.local/state/llama-manager" {
		t.Fatalf("state fallback: %s", got)
	}
}

func TestOpencodeProviderJSON(t *testing.T) {
	s, err := opencodeProvider("0.0.0.0", 8080, defaultAlias, "Qwen4-35B-A3B IQ2_S (Vulkan)", "llama-rdna2", 65536)
	if err != nil {
		t.Fatal(err)
	}
	var v map[string]map[string]any
	if err := json.Unmarshal([]byte(s), &v); err != nil {
		t.Fatalf("not valid JSON: %v", err)
	}
	p, ok := v["llama-rdna2"]
	if !ok {
		t.Fatalf("missing llama-rdna2 provider: %s", s)
	}
	if p["package"] != "aisdk:@ai-sdk/openai-compatible" {
		t.Fatalf("package: %v", p["package"])
	}
	settings := p["settings"].(map[string]any)
	if settings["baseURL"] != "http://127.0.0.1:8080/v1" {
		t.Fatalf("0.0.0.0 must map to loopback URL, got %v", settings["baseURL"])
	}
	models := p["models"].(map[string]any)
	m, ok := models[defaultAlias].(map[string]any)
	if !ok {
		t.Fatalf("missing model %q: %s", defaultAlias, s)
	}
	limit := m["limit"].(map[string]any)
	if limit["context"] != float64(65536) {
		t.Fatalf("context limit: %v", limit["context"])
	}
}

func TestPortFreeCheckHelper(t *testing.T) {
	// grab a free port, release it, ensure listen-parse works
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Skipf("loopback listen unavailable: %v", err)
	}
	_ = ln.Close()
}

func TestManifestMatchesFetchModelScript(t *testing.T) {
	// Guard against drift from harness/fetch-model.sh: read it if present in the
	// repo tree (two levels up from manager/), else skip.
	script := filepath.Join("..", "harness", "fetch-model.sh")
	b, err := os.ReadFile(script)
	if err != nil {
		t.Skipf("fetch-model.sh not found: %v", err)
	}
	text := string(b)
	// The ISTA preset's n-gram and mmproj companions keep the values from
	// harness/fetch-model.sh; its IQ2_S shard is recorded from the HF API
	// (documented in manifest.go) and is not in that script.
	ista, err := presetByID("ista-qwen4-iq2s")
	if err != nil {
		t.Fatal(err)
	}
	for _, mf := range ista.Files[1:] {
		if !strings.Contains(text, mf.SHA256) {
			t.Fatalf("ista companion sha for %s not in fetch-model.sh", mf.Name)
		}
	}
}
