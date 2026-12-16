package main

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"
)

// fakeServerEnv re-executes the test binary as a fake llama-server (see
// TestMain). The child inherits it through startServer's environment.
const fakeServerEnv = "LLAMA_MANAGER_FAKE_SERVER"

func TestMain(m *testing.M) {
	if os.Getenv(fakeServerEnv) == "1" {
		runFakeServer()
		return
	}
	os.Exit(m.Run())
}

func runFakeServer() {
	host, port, alias := defaultHost, "8080", "fake"
	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if i+1 >= len(args) {
			break
		}
		switch args[i] {
		case "--host":
			host = args[i+1]
		case "--port":
			port = args[i+1]
		case "--alias":
			alias = args[i+1]
		}
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = fmt.Fprint(w, `{"status":"ok"}`)
	})
	mux.HandleFunc("/v1/models", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = fmt.Fprintf(w, `{"object":"list","data":[{"id":%q,"object":"model"}]}`, alias)
	})
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sig
		if p := os.Getenv("LLAMA_MANAGER_FAKE_MARKER"); p != "" {
			_ = os.WriteFile(p, []byte("terminated\n"), 0o644)
		}
		os.Exit(0)
	}()
	if err := http.ListenAndServe(net.JoinHostPort(host, port), mux); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func requireLinuxProc(t *testing.T) {
	t.Helper()
	if runtime.GOOS != "linux" {
		t.Skip("start/stop process management needs Linux /proc")
	}
	if _, err := os.Stat("/proc/self/cmdline"); err != nil {
		t.Skipf("/proc unavailable: %v", err)
	}
}

// fakeServerBin symlinks the test binary under the name llama-server so the
// recorded-binary verification in stop sees the expected argv[0] basename.
func fakeServerBin(t *testing.T, dir string) string {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "llama-server")
	if err := os.Symlink(exe, link); err != nil {
		t.Fatal(err)
	}
	return link
}

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", net.JoinHostPort(defaultHost, "0"))
	if err != nil {
		t.Skipf("loopback listen unavailable: %v", err)
	}
	defer func() { _ = ln.Close() }()
	return ln.Addr().(*net.TCPAddr).Port
}

func TestStartStatusStopFakeServer(t *testing.T) {
	requireLinuxProc(t)
	dir := t.TempDir()
	state := filepath.Join(dir, "state")
	model := filepath.Join(dir, "custom.gguf")
	if err := os.WriteFile(model, []byte("dummy gguf"), 0o644); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(dir, "marker.txt")
	t.Setenv(fakeServerEnv, "1")
	t.Setenv("LLAMA_MANAGER_FAKE_MARKER", marker)

	opts := startOptions{
		ServerBin: fakeServerBin(t, dir),
		Model:     model,
		Alias:     defaultAlias,
		Host:      defaultHost,
		Port:      freePort(t),
		StateDir:  state,
		Timeout:   15 * time.Second,
	}
	ctx := context.Background()
	rec, err := startServer(ctx, &opts)
	if err != nil {
		t.Fatalf("startServer: %v (log: %s)", err, tailFile(logFilePath(state), 5))
	}
	t.Cleanup(func() { _, _ = stopServer(state, 5*time.Second) })
	if !processAlive(rec.PID) {
		t.Fatalf("pid %d not alive after start", rec.PID)
	}

	// Double start must be refused.
	if _, derr := startServer(ctx, &opts); derr == nil || !strings.Contains(derr.Error(), "already running") {
		t.Fatalf("double start: err=%v, want already-running refusal", derr)
	}

	st, err := serverStatus(ctx, state)
	if err != nil {
		t.Fatal(err)
	}
	if !st.Healthy {
		t.Fatalf("not healthy: alive=%v health=%+v", st.Alive, st.Health)
	}
	found := false
	for _, id := range st.Models {
		if id == defaultAlias {
			found = true
		}
	}
	if !found {
		t.Fatalf("/v1/models ids %v missing %q", st.Models, defaultAlias)
	}

	msg, err := stopServer(state, 10*time.Second)
	if err != nil {
		t.Fatalf("stopServer: %v", err)
	}
	if !strings.Contains(msg, "SIGTERM") {
		t.Fatalf("stop message %q does not mention SIGTERM", msg)
	}
	if processAlive(rec.PID) {
		t.Fatalf("pid %d still alive after stop", rec.PID)
	}
	if _, serr := os.Stat(marker); serr != nil {
		t.Fatalf("fake server did not receive SIGTERM (marker): %v", serr)
	}
	if _, serr := os.Stat(pidFilePath(state)); !os.IsNotExist(serr) {
		t.Fatalf("pidfile should be removed after stop, stat err=%v", serr)
	}
	// Idempotent second stop.
	msg, err = stopServer(state, time.Second)
	if err != nil || !strings.Contains(msg, "not running") {
		t.Fatalf("second stop: msg=%q err=%v", msg, err)
	}
}

func TestStopRefusesForeignPid(t *testing.T) {
	requireLinuxProc(t)
	dir := t.TempDir()
	state := filepath.Join(dir, "state")
	if err := os.MkdirAll(state, 0o755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("sleep", "30")
	if err := cmd.Start(); err != nil {
		t.Skipf("sleep unavailable: %v", err)
	}
	t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
	rec := &pidRecord{
		PID:       cmd.Process.Pid,
		ServerBin: filepath.Join(dir, "llama-server"),
		Host:      defaultHost,
		Port:      1,
		Model:     filepath.Join(dir, "custom.gguf"),
		StartedAt: time.Now().UTC(),
	}
	if err := savePidRecord(state, rec); err != nil {
		t.Fatal(err)
	}
	if _, err := stopServer(state, time.Second); err == nil || !strings.Contains(err.Error(), "refusing") {
		t.Fatalf("foreign stop: err=%v, want refusal", err)
	}
	if !processAlive(cmd.Process.Pid) {
		t.Fatal("foreign process was signalled")
	}
}

func TestStartRefusesBusyPort(t *testing.T) {
	requireLinuxProc(t)
	ln, err := net.Listen("tcp", net.JoinHostPort(defaultHost, "0"))
	if err != nil {
		t.Skipf("loopback listen unavailable: %v", err)
	}
	defer func() { _ = ln.Close() }()
	dir := t.TempDir()
	model := filepath.Join(dir, "custom.gguf")
	if werr := os.WriteFile(model, []byte("dummy"), 0o644); werr != nil {
		t.Fatal(werr)
	}
	opts := startOptions{
		ServerBin: fakeServerBin(t, dir),
		Model:     model,
		Alias:     defaultAlias,
		Host:      defaultHost,
		Port:      ln.Addr().(*net.TCPAddr).Port,
		StateDir:  filepath.Join(dir, "state"),
		Timeout:   5 * time.Second,
	}
	_, err = startServer(context.Background(), &opts)
	if err == nil || !strings.Contains(err.Error(), "port busy") {
		t.Fatalf("busy port start: err=%v, want port-busy refusal", err)
	}
}

func TestStopCleansStalePidfile(t *testing.T) {
	dir := t.TempDir()
	rec := &pidRecord{PID: 999999, ServerBin: "/x/llama-server", Host: defaultHost, Port: 1, Model: "/x/m.gguf", StartedAt: time.Now().UTC()}
	if err := savePidRecord(dir, rec); err != nil {
		t.Fatal(err)
	}
	msg, err := stopServer(dir, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(msg, "stale pidfile") {
		t.Fatalf("msg=%q, want stale pidfile cleanup", msg)
	}
	if _, err := os.Stat(pidFilePath(dir)); !os.IsNotExist(err) {
		t.Fatalf("stale pidfile not removed, stat err=%v", err)
	}
}

func httptestServer(t *testing.T, content []byte) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/"+shard1Name {
			_, _ = w.Write(content)
			return
		}
		http.NotFound(w, r)
	}))
}

func captureStdout(t *testing.T, fn func() error) (string, error) {
	t.Helper()
	old := os.Stdout
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	os.Stdout = w
	fnErr := fn()
	_ = w.Close()
	os.Stdout = old
	b, _ := io.ReadAll(r)
	return string(b), fnErr
}

func TestCommandsStartStatusStop(t *testing.T) {
	requireLinuxProc(t)
	dir := t.TempDir()
	state := filepath.Join(dir, "state")
	model := filepath.Join(dir, "custom.gguf")
	if err := os.WriteFile(model, []byte("dummy gguf"), 0o644); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(dir, "marker.txt")
	t.Setenv(fakeServerEnv, "1")
	t.Setenv("LLAMA_MANAGER_FAKE_MARKER", marker)
	t.Setenv("LLAMA_SERVER_BIN", fakeServerBin(t, dir))
	t.Setenv(allowX570Env, "1")
	port := freePort(t)

	out, err := captureStdout(t, func() error {
		return cmdStart([]string{"--state-dir", state, "--model", model, "--port", fmt.Sprint(port)})
	})
	if err != nil {
		t.Fatalf("cmdStart: %v (out=%s)", err, out)
	}
	if !strings.Contains(out, "llama-server running") || !strings.Contains(out, fmt.Sprintf(":%d/v1", port)) {
		t.Fatalf("cmdStart output missing run info: %q", out)
	}
	t.Cleanup(func() { _, _ = stopServer(state, 5*time.Second) })

	out, err = captureStdout(t, func() error { return cmdStatus([]string{"--state-dir", state}) })
	if err != nil {
		t.Fatalf("cmdStatus: %v (out=%s)", err, out)
	}
	if !strings.Contains(out, "healthy=true") || !strings.Contains(out, defaultAlias) {
		t.Fatalf("cmdStatus output: %q", out)
	}

	out, err = captureStdout(t, func() error { return cmdStop([]string{"--state-dir", state, "--timeout", "10s"}) })
	if err != nil {
		t.Fatalf("cmdStop: %v (out=%s)", err, out)
	}
	if !strings.Contains(out, "SIGTERM") {
		t.Fatalf("cmdStop output: %q", out)
	}
	if _, err := os.Stat(marker); err != nil {
		t.Fatalf("fake server did not receive SIGTERM: %v", err)
	}
}

func TestCmdStartNoDownloadMissing(t *testing.T) {
	dir := t.TempDir()
	t.Setenv(allowX570Env, "1")
	t.Setenv("LLAMA_SERVER_BIN", filepath.Join(dir, "llama-server"))
	err := cmdStart([]string{
		"--state-dir", filepath.Join(dir, "state"),
		"--models-dir", filepath.Join(dir, "models"),
		"--no-download",
	})
	if err == nil || !strings.Contains(err.Error(), "download") {
		t.Fatalf("err=%v, want missing-models guidance mentioning download", err)
	}
}

func TestCmdDownloadAndOpencodeConfig(t *testing.T) {
	content := []byte("tiny shard bytes for cmd download")
	srv := httptestServer(t, content)
	defer srv.Close()

	saved := modelCatalog
	for i := range modelCatalog {
		if modelCatalog[i].ID == defaultPresetID {
			modelCatalog[i].Files = []modelFile{{Remote: shard1Name, Name: shard1Name, SHA256: hashOf(content), Size: int64(len(content))}}
		}
	}
	defer func() { modelCatalog = saved }()

	dir := t.TempDir()
	out, err := captureStdout(t, func() error {
		return cmdDownload([]string{"--models-dir", dir, "--base-url", srv.URL})
	})
	if err != nil {
		t.Fatalf("cmdDownload: %v (out=%s)", err, out)
	}
	if !strings.Contains(out, "VERIFIED") {
		t.Fatalf("cmdDownload output: %q", out)
	}

	out, err = captureStdout(t, func() error {
		return cmdOpencodeConfig([]string{"--port", "9999", "--preset", "ista-qwen4-iq2s"})
	})
	if err != nil {
		t.Fatalf("cmdOpencodeConfig: %v", err)
	}
	if !strings.Contains(out, "http://127.0.0.1:9999/v1") || !strings.Contains(out, defaultAlias) {
		t.Fatalf("opencode-config output: %q", out)
	}

	out, err = captureStdout(t, cmdVersion)
	if err != nil || !strings.Contains(out, "llama-manager "+version) {
		t.Fatalf("cmdVersion: out=%q err=%v", out, err)
	}
}

func FuzzLoadPidRecord(f *testing.F) {
	f.Add([]byte("{}"))
	f.Add([]byte("not json"))
	f.Add([]byte(`{"pid":1,"server_bin":"/x/llama-server"}`))
	f.Add([]byte(`{"pid":"x"}`))
	f.Fuzz(func(t *testing.T, data []byte) {
		dir := t.TempDir()
		if err := os.WriteFile(pidFilePath(dir), data, 0o644); err != nil {
			t.Fatal(err)
		}
		rec, err := loadPidRecord(dir)
		if err != nil {
			return
		}
		if rec.PID < 0 {
			t.Fatalf("negative pid parsed from %q", data)
		}
	})
}
