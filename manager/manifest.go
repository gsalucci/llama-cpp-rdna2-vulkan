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

// Model manifest: the IQ3_XXS build, its n-gram shard (served by llama-server
// as --ple) and the vision projector. Values copied from harness/fetch-model.sh
// (HF API metadata, 2026-12-09); huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF
// is the only download source (MISSION.md download allowlist).
const defaultHFBase = "https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/main"

const (
	shard1Name   = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"
	shard2Name   = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf"
	mmprojName   = "mmproj-Qwen4-35B-A3B-BF16.gguf"
	defaultAlias = "qwen4-35b-a3b"
)

type modelFile struct {
	Remote string // path on the HF repo
	Name   string // local file name in the models directory
	SHA256 string
	Size   int64
}

var modelManifest = []modelFile{
	{
		Remote: "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf",
		Name:   shard1Name,
		SHA256: "6c9edd5ee7913f23bb57160408b0f9c7acf9d92354b84dcaba7bdbc0a0e5b033",
		Size:   15537914144,
	},
	{
		Remote: "ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf",
		Name:   shard2Name,
		SHA256: "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e",
		Size:   21760487616,
	},
	{
		Remote: "mmproj-Qwen4-35B-A3B-BF16.gguf",
		Name:   mmprojName,
		SHA256: "93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a",
		Size:   902822048,
	},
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
func ensureModels(ctx context.Context, dir, base string, client *http.Client) (map[string]string, error) {
	if err := os.MkdirAll(dir, 0o750); err != nil {
		return nil, err
	}
	out := make(map[string]string, len(modelManifest))
	var mu sync.Mutex
	var wg sync.WaitGroup
	errCh := make(chan error, len(modelManifest))
	for _, mf := range modelManifest {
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
func verifiedManifestPaths(dir string) (map[string]string, error) {
	paths := make(map[string]string, len(modelManifest))
	for _, mf := range modelManifest {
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
