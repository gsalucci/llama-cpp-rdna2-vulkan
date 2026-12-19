package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

// Model catalog: downloadable presets, one per model+quantization+arch.
// Sizes and SHA-256 come from HF API metadata (blobs=true), recorded
// 2026-12-15. The ISTA preset's n-gram and mmproj companions keep the
// values from harness/fetch-model.sh (verified there); its IQ2_S shard
// replaces the former IQ3_XXS default (owner decision 2026-12-15:
// Q2-class maximum compression across all presets).
const (
	shard1Name   = "Qwen4-35B-A3B-GSQ-RCO-IQ2_S-00001-of-00002.gguf"
	shard2Name   = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf"
	mmprojName   = "mmproj-Qwen4-35B-A3B-BF16.gguf"
	defaultAlias = "qwen4-35b-a3b"

	archQwen4     = "qwen4"
	archFlint     = "flint"
	archQwen35moe = "qwen35moe"
	archBailing3  = "bailing3"
	archMinicpm5  = "minicpm5"
	archZaya      = "zaya"
	archLfm2moe   = "lfm2moe"

	ukisaiMmprojName   = "mmproj-BF16.gguf"
	flintModelName     = "flint-v1.1-UD-IQ2_XXS.gguf"
	tielModelName      = "Tiel-Coder-35B-A3B-MTP-UD-Q3_K_XL.gguf"
	ling3TinyModelName = "Ling-3.0-tiny-Q4_K_M.gguf"
	minicpm5ModelName  = "MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
	zayaModelName      = "Zaya1.5-8B-Diffusion-Q4_K_M.gguf"
	lfm24ModelName     = "LFM2.5-24B-A2B-QAD-Q4_0.gguf"
	archGeneric        = "generic"
)

type modelFile struct {
	Remote string // path on the HF repo
	Name   string // local file name in the models directory
	SHA256 string
	Size   int64
}

// modelPreset is one downloadable model choice.
type modelPreset struct {
	ID       string
	Display  string // human name (OpenCode model display)
	Arch     string // "qwen4" | "flint" | "qwen35moe" | "generic" — selects server flags
	Alias    string // model id served at /v1/models (OpenCode model key)
	BaseURL  string // HF resolve base for Remote paths
	Files    []modelFile
	Main     string // local Name passed as -m
	Ple      string // local Name passed as --ple ("" = none)
	Mmproj   string // local Name passed as --mmproj ("" = none)
	Ctx      int    // default context tokens
	MoeCache int    // default MoE expert cache MiB
}

const defaultPresetID = "unsloth-flint-iq2xxs"

var modelCatalog = []modelPreset{
	{
		ID: "ista-qwen4-iq2s", Display: "Qwen4-35B-A3B IQ2_S (Vulkan)", Arch: archQwen4,
		Alias:   defaultAlias,
		BaseURL: "https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/main",
		Files: []modelFile{
			{Remote: "Qwen4-35B-A3B-GSQ-RCO-IQ2_S-00001-of-00002.gguf", Name: shard1Name,
				SHA256: "d7d93422aa6c6dc9b98aec2e641f4d623c01345e51a7252056694c794e09af11", Size: 13386391840},
			{Remote: "ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf", Name: shard2Name,
				SHA256: "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e", Size: 21760487616},
			{Remote: "mmproj-Qwen4-35B-A3B-BF16.gguf", Name: mmprojName,
				SHA256: "93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a", Size: 902822048},
		},
		Main: shard1Name, Ple: shard2Name, Mmproj: mmprojName, Ctx: 262144, MoeCache: 1664,
	},
	{
		ID: "ukisai-qwen4-iq2xxs", Display: "Swift-Qwen4-35B-A3B IQ2_XXS (Vulkan)", Arch: archQwen4,
		Alias:   defaultAlias,
		BaseURL: "https://huggingface.co/ukisai/Swift-Qwen4-35B-A3B-GGUF/resolve/main",
		Files: []modelFile{
			{Remote: "IQ2_XXS/Swift-Qwen4-35B-A3B-IQ2_XXS-00001-of-00002.gguf", Name: "Swift-Qwen4-35B-A3B-IQ2_XXS-00001-of-00002.gguf",
				SHA256: "974eca695be98d42b9614b0d212885faa7fbc244a17bce61581764d949259d44", Size: 11876524000},
			{Remote: "IQ2_XXS/Swift-Qwen4-35B-A3B-IQ2_XXS-00002-of-00002.gguf", Name: "Swift-Qwen4-35B-A3B-IQ2_XXS-00002-of-00002.gguf",
				SHA256: "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4", Size: 11520258240},
			{Remote: ukisaiMmprojName, Name: ukisaiMmprojName,
				SHA256: "1cc9c43b7d4eaa61d72849cd96ea6c9d3728ddaf4b021ef5cb5a0afe010e013c", Size: 902822016},
		},
		Main: "Swift-Qwen4-35B-A3B-IQ2_XXS-00001-of-00002.gguf", Mmproj: ukisaiMmprojName, Ctx: 262144, MoeCache: 1664,
	},
	{
		ID: "unsloth-flint-iq2xxs", Display: "Flint-v1.1 IQ2_XXS (Vulkan)", Arch: archFlint,
		Alias:   "flint-40b",
		BaseURL: "https://huggingface.co/unsloth/flint-v1.1-GGUF/resolve/main",
		Files: []modelFile{
			{Remote: flintModelName, Name: flintModelName,
				SHA256: "0c978b0e0bf711c5224cb3b25fa5c6acbc5ebd87f1a037359c2e3dd122aa00bd", Size: 11904874240},
		},
		Main: flintModelName, Ctx: 262144, MoeCache: 3072,
	},
	{
		ID: "tiel-coder-q3xl", Display: "Tiel-Coder-35B-A3B Q3_K_XL (Vulkan)", Arch: archQwen35moe,
		Alias:   "tiel-coder-35b",
		BaseURL: "https://huggingface.co/peculiar-ragdoll/Tiel-Coder-35B-A3B-GGUF-MTP/resolve/main",
		Files: []modelFile{
			{Remote: tielModelName, Name: tielModelName,
				SHA256: "46b8fbeba6e888c9a101e49cc717baa9bb8dfa0d203ec7b3185288159543ec14", Size: 17234935648},
		},
		Main: tielModelName, Ctx: 229376, MoeCache: 2048,
	},
	{
		// Ling 3.0 generation: 7.9B total / 1.3B active MoE with KDA+MLA
		// hybrid attention, 131072 trained context (256K via YaRN) and
		// built-in MTP layers. Q4_K_M is 4.82 GiB and fits fully in VRAM.
		ID: "ling-3.0-tiny-q4km", Display: "Ling-3.0-tiny Q4_K_M (Vulkan)", Arch: archBailing3,
		Alias:   "ling-3.0-tiny",
		BaseURL: "https://huggingface.co/inclusionAI/Ling-3.0-tiny-GGUF/resolve/main",
		Files: []modelFile{
			{Remote: ling3TinyModelName, Name: ling3TinyModelName,
				SHA256: "246d67d45f5b0c7447ca0ce0bdb8b46b8a47b593c5068635dc16422c051d7be9", Size: 4823894944},
		},
		Main: ling3TinyModelName, Ctx: 131072,
	},
	{
		// MiniCPM5: 15B total / 2.5B active MoE, 512K trained context,
		// hybrid thinking, agentic post-training. Q4_K_M is 9.12 GB, so
		// experts stay host-resident with a VRAM MoE cache.
		ID: "minicpm5-15b-a2.5b-q4km", Display: "MiniCPM5-15B-A2.5B Q4_K_M (Vulkan)", Arch: archMinicpm5,
		Alias:   "minicpm5-15b-a2.5b",
		BaseURL: "https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF/resolve/main",
		Files: []modelFile{
			{Remote: minicpm5ModelName, Name: minicpm5ModelName,
				SHA256: "658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523", Size: 9115883936},
		},
		Main: minicpm5ModelName, Ctx: 262144, MoeCache: 1664,
	},
	{
		// ZAYA1.5-8B-Diffusion: 8.8B total / 1.3B active (16 experts, top-1)
		// with self-speculative diffusion draft heads. Q4_K_M 5.61 GB fits
		// fully in 8 GB VRAM; the zaya1 arch is supported by this build.
		ID: "zaya1.5-8b-diffusion-q4km", Display: "ZAYA1.5-8B-Diffusion Q4_K_M (Vulkan)", Arch: archZaya,
		Alias:   "zaya1.5-8b-diffusion",
		BaseURL: "https://huggingface.co/Zyphra/ZAYA1.5-8B-Diffusion-GGUF/resolve/main",
		Files: []modelFile{
			{Remote: zayaModelName, Name: zayaModelName,
				SHA256: "bc3200b06c84314d1cf08e03df7cd632cadee3c78572664b96a755ec3c87e0e1", Size: 5614457952},
		},
		Main: zayaModelName, Ctx: 131072,
	},
	{
		// LFM2.5-24B-A2B: 24B total / 2.45B active MoE, 131072 context.
		// QAD-Q4_0 is Liquid's quantization-aware-distilled Q4_0 checkpoint
		// (trained to recover Q4_0 accuracy loss), 13.58 GB -> MoE cache path.
		ID: "lfm2.5-24b-a2b-qad-q4", Display: "LFM2.5-24B-A2B QAD-Q4_0 (Vulkan)", Arch: archLfm2moe,
		Alias:   "lfm2.5-24b-a2b",
		BaseURL: "https://huggingface.co/LiquidAI/LFM2.5-24B-A2B-GGUF/resolve/main",
		Files: []modelFile{
			{Remote: lfm24ModelName, Name: lfm24ModelName,
				SHA256: "d1c03f73ecaf61017d70419eec9e5dc0b05d50ae26c23d522829b934fbabf8a5", Size: 13578190880},
		},
		Main: lfm24ModelName, Ctx: 131072, MoeCache: 4096,
	},
}

func presetByID(id string) (*modelPreset, error) {
	for i := range modelCatalog {
		if modelCatalog[i].ID == id {
			return &modelCatalog[i], nil
		}
	}
	return nil, fmt.Errorf("unknown preset %q (see `llama-manager models`)", id)
}

func (p *modelPreset) totalSize() int64 {
	var n int64
	for _, f := range p.Files {
		n += f.Size
	}
	return n
}

// presetDir is the per-preset directory under the models root.
func presetDir(modelsDir string, p *modelPreset) string {
	return filepath.Join(modelsDir, p.ID)
}

// resolveBase picks the download base: explicit override (tests/mirrors)
// wins over the preset's own repo base.
func resolveBase(override string, p *modelPreset) string {
	if override != "" {
		return override
	}
	return p.BaseURL
}

// copyBufSize is the streaming buffer for downloads and hashing: large
// enough to saturate NVMe/loopback without syscall churn (measured on a
// Ryzen 5700X: ~1.8 GB/s hashing with SHA-NI at the default buffer too, the
// win here is fewer syscalls on the download path).
const copyBufSize = 1 << 20

func sha256File(path string) (string, error) {
	f, err := os.Open(path) //nolint:gosec // path is built from the fixed manifest under the models dir
	if err != nil {
		return "", err
	}
	defer func() { _ = f.Close() }()
	h := sha256.New()
	if _, err := io.CopyBuffer(h, f, make([]byte, copyBufSize)); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// verifyFile reports whether path has exactly the expected size and SHA-256.
func verifyFile(path string, wantSHA string, wantSize int64) (bool, error) {
	fi, err := os.Stat(path)
	if err != nil {
		if os.IsNotExist(err) {
			return false, nil
		}
		return false, err
	}
	if fi.Size() != wantSize {
		return false, nil
	}
	got, err := sha256File(path)
	if err != nil {
		return false, err
	}
	return got == wantSHA, nil
}

type progressWriter struct {
	total int64
	done  int64
	last  int64
	out   io.Writer
	name  string
}

func (w *progressWriter) Write(p []byte) (int, error) {
	w.done += int64(len(p))
	if w.total > 0 && w.done-w.last >= 64<<20 {
		w.last = w.done
		_, _ = fmt.Fprintf(w.out, "  %s: %d/%d MiB (%.0f%%)\n", w.name, w.done>>20, w.total>>20, 100*float64(w.done)/float64(w.total))
	}
	return len(p), nil
}

// downloadFile fetches url into dest via dest+".part" (resuming a partial file
// when the server honours Range), verifies size+SHA-256, then renames into place.
func downloadFile(ctx context.Context, client *http.Client, url, dest string, wantSHA string, wantSize int64) error {
	part := dest + ".part"
	var offset int64
	if fi, err := os.Stat(part); err == nil && fi.Size() > 0 && fi.Size() < wantSize {
		offset = fi.Size()
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	if offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
	}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer func() { _ = resp.Body.Close() }()

	appendMode := offset > 0 && resp.StatusCode == http.StatusPartialContent
	switch resp.StatusCode {
	case http.StatusOK:
		appendMode = false
		offset = 0
	case http.StatusPartialContent:
		// resume accepted
	default:
		return fmt.Errorf("GET %s: %s", url, resp.Status)
	}

	flags := os.O_CREATE | os.O_WRONLY | os.O_TRUNC
	if appendMode {
		flags = os.O_CREATE | os.O_WRONLY | os.O_APPEND
	}
	f, err := os.OpenFile(part, flags, 0o644) //nolint:gosec // part path is dest+".part" inside the models dir
	if err != nil {
		return err
	}
	if offset > 0 && appendMode {
		fmt.Printf("resuming %s at %d/%d bytes\n", filepath.Base(dest), offset, wantSize)
	} else {
		fmt.Printf("downloading %s (%d bytes) from %s\n", filepath.Base(dest), wantSize, url)
	}
	pw := &progressWriter{total: wantSize, done: offset, out: os.Stdout, name: filepath.Base(dest)}
	if _, cerr := io.CopyBuffer(io.MultiWriter(f, pw), resp.Body, make([]byte, copyBufSize)); cerr != nil {
		_ = f.Close()
		return fmt.Errorf("download interrupted (partial file kept for resume): %w", cerr)
	}
	if cerr := f.Close(); cerr != nil {
		return cerr
	}

	ok, err := verifyFile(part, wantSHA, wantSize)
	if err != nil {
		return err
	}
	if !ok {
		fi, _ := os.Stat(part)
		var sz int64 = -1
		if fi != nil {
			sz = fi.Size()
		}
		_ = os.Remove(part)
		return fmt.Errorf("VERIFY FAILED: %s size=%d want=%d (file removed)", filepath.Base(dest), sz, wantSize)
	}
	if err := os.Rename(part, dest); err != nil {
		return err
	}
	fmt.Printf("VERIFIED: %s sha256=%s size=%d\n", filepath.Base(dest), wantSHA, wantSize)
	return nil
}

// ensureModels makes every manifest file present in dir with the right hash,
// downloading (or re-downloading a stale file) when needed. Files are handled
// in parallel (one goroutine per manifest entry): hashing saturates SHA-NI
// cores and the CDN rarely saturates on a single connection, so wall-clock
// time drops roughly with the file count on both paths. Returns the resolved
// local paths keyed by manifest name; on failure the first error wins and
// finished files stay downloaded/verified for the next run.
func ensureModels(ctx context.Context, dir string, preset *modelPreset, baseOverride string, client *http.Client) (map[string]string, error) {
	if err := os.MkdirAll(dir, 0o750); err != nil {
		return nil, err
	}
	base := resolveBase(baseOverride, preset)
	out := make(map[string]string, len(preset.Files))
	var mu sync.Mutex
	var wg sync.WaitGroup
	errCh := make(chan error, len(preset.Files))
	for _, mf := range preset.Files {
		wg.Add(1)
		go func(mf modelFile) {
			defer wg.Done()
			dest := filepath.Join(dir, mf.Name)
			ok, err := verifyFile(dest, mf.SHA256, mf.Size)
			if err != nil {
				errCh <- err
				return
			}
			if ok {
				fmt.Printf("OK (cached): %s\n", mf.Name)
			} else {
				if _, serr := os.Stat(dest); serr == nil {
					fmt.Printf("STALE (sha/size mismatch, redownloading): %s\n", mf.Name)
					_ = os.Remove(dest)
				}
				url := strings.TrimRight(base, "/") + "/" + mf.Remote
				if err := downloadFile(ctx, client, url, dest, mf.SHA256, mf.Size); err != nil {
					errCh <- err
					return
				}
			}
			mu.Lock()
			out[mf.Name] = dest
			mu.Unlock()
		}(mf)
	}
	wg.Wait()
	close(errCh)
	if err := <-errCh; err != nil {
		return nil, err
	}
	return out, nil
}

// verifiedManifestPaths returns local paths only when every manifest file in
// dir already verifies; otherwise it names the first missing/stale file.
func verifiedManifestPaths(dir string, preset *modelPreset) (map[string]string, error) {
	paths := make(map[string]string, len(preset.Files))
	for _, mf := range preset.Files {
		p := filepath.Join(dir, mf.Name)
		ok, err := verifyFile(p, mf.SHA256, mf.Size)
		if err != nil {
			return nil, err
		}
		if !ok {
			return nil, fmt.Errorf("%s missing or stale in %s; run `llama-manager download` first (or drop --no-download)", mf.Name, dir)
		}
		paths[mf.Name] = p
	}
	return paths, nil
}

func httpClient() *http.Client {
	// No overall timeout: model files are tens of GiB.
	return &http.Client{Timeout: 0}
}
