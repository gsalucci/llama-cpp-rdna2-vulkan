package main

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func benchData(size int) []byte {
	b := make([]byte, size)
	for i := range b {
		b[i] = byte(i % 251)
	}
	return b
}

func benchServer(data []byte) *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "blob", time.Time{}, bytes.NewReader(data))
	}))
}

func BenchmarkDownloadFile(b *testing.B) {
	data := benchData(256 << 20)
	srv := benchServer(data)
	defer srv.Close()
	sha := hashOf(data)
	size := int64(len(data))
	dest := filepath.Join(b.TempDir(), "blob.bin")
	ctx := context.Background()
	b.SetBytes(size)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		_ = os.Remove(dest)
		if err := downloadFile(ctx, httpClient(), srv.URL+"/blob", dest, sha, size); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkVerifyFile(b *testing.B) {
	data := benchData(512 << 20)
	path := filepath.Join(b.TempDir(), "blob.bin")
	if err := os.WriteFile(path, data, 0o600); err != nil {
		b.Fatal(err)
	}
	sha := hashOf(data)
	b.SetBytes(int64(len(data)))
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		ok, err := verifyFile(path, sha, int64(len(data)))
		if err != nil || !ok {
			b.Fatalf("verify: ok=%v err=%v", ok, err)
		}
	}
}

func BenchmarkEnsureModelsLocal(b *testing.B) {
	data := benchData(128 << 20)
	srv := benchServer(data)
	defer srv.Close()
	sha := hashOf(data)
	size := int64(len(data))

	saved := modelManifest
	modelManifest = []modelFile{
		{Remote: "a.bin", Name: "a.bin", SHA256: sha, Size: size},
		{Remote: "b.bin", Name: "b.bin", SHA256: sha, Size: size},
		{Remote: "c.bin", Name: "c.bin", SHA256: sha, Size: size},
	}
	defer func() { modelManifest = saved }()

	b.SetBytes(3 * size)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		dir := b.TempDir()
		if _, err := ensureModels(context.Background(), dir, srv.URL, httpClient()); err != nil {
			b.Fatal(err)
		}
	}
}
