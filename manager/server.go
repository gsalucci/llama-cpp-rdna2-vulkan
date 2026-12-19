package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	pidFileName = "llama-server.json"
	logFileName = "llama-server.log"
)

type pidRecord struct {
	PID       int       `json:"pid"`
	ServerBin string    `json:"server_bin"`
	Host      string    `json:"host"`
	Port      int       `json:"port"`
	Model     string    `json:"model"`
	Preset    string    `json:"preset,omitempty"`
	StartedAt time.Time `json:"started_at"`
}

func pidFilePath(dir string) string { return filepath.Join(dir, pidFileName) }
func logFilePath(dir string) string { return filepath.Join(dir, logFileName) }

func loadPidRecord(dir string) (*pidRecord, error) {
	b, err := os.ReadFile(pidFilePath(dir))
	if err != nil {
		return nil, err
	}
	var r pidRecord
	if err := json.Unmarshal(b, &r); err != nil {
		return nil, fmt.Errorf("corrupt pidfile %s: %w", pidFilePath(dir), err)
	}
	return &r, nil
}

func savePidRecord(dir string, r *pidRecord) error {
	if err := os.MkdirAll(dir, 0o750); err != nil {
		return err
	}
	b, err := json.MarshalIndent(r, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(pidFilePath(dir), b, 0o600)
}

// processAlive reports whether pid exists and is not a zombie.
func processAlive(pid int) bool {
	if pid <= 0 {
		return false
	}
	if err := syscall.Kill(pid, 0); err != nil {
		return false
	}
	// A zombie still answers kill(pid, 0); check /proc state when available.
	b, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return true
	}
	s := string(b)
	// Field 3 (state) follows the parenthesised comm.
	i := strings.LastIndex(s, ") ")
	if i < 0 || i+2 >= len(s) {
		return true
	}
	return s[i+2] != 'Z'
}

// procCmdline returns the NUL-separated argv of pid from /proc.
func procCmdline(pid int) ([]string, error) {
	b, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", pid))
	if err != nil {
		return nil, err
	}
	parts := strings.Split(strings.TrimRight(string(b), "\x00"), "\x00")
	return parts, nil
}

// verifyRecordedProcess checks the pid in the record is really the llama-server
// we started (argv[0] matches the recorded binary, allowing the Nix wrapper's
// .real sibling, and argv contains the recorded model path). This is what stops
// `stop` from ever signalling a foreign llama-server (e.g. llama-swap's).
func verifyRecordedProcess(r *pidRecord) error {
	args, err := procCmdline(r.PID)
	if err != nil {
		// No /proc (non-Linux): cannot verify; refuse rather than guess.
		return fmt.Errorf("cannot verify pid %d (refusing to signal it): %w", r.PID, err)
	}
	if len(args) == 0 {
		return fmt.Errorf("pid %d has empty cmdline; refusing to signal it", r.PID)
	}
	base := filepath.Base(args[0])
	want := filepath.Base(r.ServerBin)
	if base != want && base != want+".real" {
		return fmt.Errorf("pid %d is %q, not the recorded server %q; refusing to signal it (stale pidfile? remove %s)", r.PID, args[0], r.ServerBin, pidFileName)
	}
	for _, a := range args {
		if a == r.Model {
			return nil
		}
	}
	return fmt.Errorf("pid %d argv does not contain the recorded model %q; refusing to signal it", r.PID, r.Model)
}

func resolveServerBin(cliFlag string) (string, error) {
	if cliFlag != "" {
		return cliFlag, nil
	}
	if v := os.Getenv("LLAMA_SERVER_BIN"); v != "" {
		return v, nil
	}
	if p, err := exec.LookPath("llama-server"); err == nil {
		return p, nil
	}
	return "", fmt.Errorf("llama-server not found: install with Nix (nix run .#manager or nix profile install .#manager) so the wrapped Vulkan build is wired in, or set LLAMA_SERVER_BIN")
}

// buildServerArgs: measured on the RX 6600 (2026-12-13, E41) — the old
// shipping split (-ngl 42 -cmoe, 131072 f16 KV) measured 5.0 tok/s here.
// Winner: all dense weights on GPU, experts host-resident but pinned in RAM
// (-lm none) with a 3072 MiB VRAM MoE cache for hot experts (misses upload
// over PCIe, cpu-share 0), q8_0 KV cache (frees VRAM for the expert cache),
// flash attention, MTP speculation. Measured: ~30 tok/s generation,
// ~295 tok/s long-prompt prefill at context 65536.
func buildServerArgs(opts *startOptions) []string {
	args := []string{"-m", opts.Model}
	if opts.Mmproj != "" {
		args = append(args, "--mmproj", opts.Mmproj)
	}
	switch opts.Arch {
	case archFlint:
		// Based on the validated consumer-GPU recipe (RTX 3060 12GB): all
		// experts in pinned RAM, freed VRAM spent on the MoE cache, ngram
		// speculation. Measured on the RX 6600: cpu-share 0 (all misses
		// uploaded) beats the recipe's 0.95 by 2x here (E43); q4_0 KV plus
		// -b 4096 -ub 2048 gives 262144 context at 31 tok/s and ~592 tok/s
		// prefill, and passes the 32k/64k needle test (E53). q8 KV at 64k
		// prefill hit vk::DeviceLostError under the same VRAM budget.
		args = append(args, "-ngl", "99", "-ncmoe", "49", "-lm", "none",
			"--moe-cache-mib", strconv.Itoa(opts.MoeCacheMiB), "--moe-cache-cpu-share", "0",
			"-c", strconv.Itoa(opts.Context), "--parallel", "1", "-lv", "4",
			"-b", "4096", "-ub", "2048",
			"-fa", "1", "-ctk", "q4_0", "-ctv", "q4_0",
			"--spec-type", "ngram-map-k", "--fit", "off")
	case archQwen4:
		// E54: q4_0 KV + -b 4096 -ub 768 holds 262144 context at 34-35
		// tok/s generation and passes the 64k needle (3/3). -ub 1024 had
		// slightly faster 4k prefill but lost the Vulkan device
		// (DeviceLostError) at 64k on this VRAM budget; -ub 2048 failed
		// already at 32k.
		args = append(args, "--no-mmproj-offload", "-ngl", "99", "-cmoe", "-lm", "none",
			"--moe-cache-mib", strconv.Itoa(opts.MoeCacheMiB), "-c", strconv.Itoa(opts.Context),
			"--parallel", "1", "-lv", "4", "--image-min-tokens", "1024",
			"-b", "4096", "-ub", "768",
			"-fa", "1", "-ctk", "q4_0", "-ctv", "q4_0", "--spec-type", "draft-mtp")
		if opts.Ple != "" {
			args = append(args, "--ple", opts.Ple)
		}
	case archQwen35moe:
		// Tiel-Coder Q3_K_XL: MTP head present, no mmproj/PLE. E54:
		// 229376 context at cache 2048 measured 25 tok/s; 245760 at
		// cache 1408 drops to ~20 tok/s (cache 2560 at 196k broke quality).
		args = append(args, "-ngl", "99", "-cmoe", "-lm", "none",
			"--moe-cache-mib", strconv.Itoa(opts.MoeCacheMiB), "-c", strconv.Itoa(opts.Context),
			"--parallel", "1", "-lv", "4",
			"-b", "4096", "-ub", "1024", "-fa", "1",
			"-ctk", "q4_0", "-ctv", "q4_0",
			"--spec-type", "draft-mtp", "--fit", "off")
	case archBailing3:
		// Ling-3.0-tiny: 7.9B total / 1.3B active, Q4_K_M 4.82 GiB fits
		// fully in 8 GB VRAM, so no expert cache: full offload, q4_0 KV
		// for the 131072 context. -ub 512: at -ub 2048 a 32k-token prefill
		// lost the Vulkan device (vk::DeviceLostError, VRAM pressure);
		// -ub 512 completed the same prefill. It ships MTP layers; the
		// preset starts with speculation off until draft-mtp is measured.
		args = append(args, "-ngl", "99", "-lm", "none",
			"-c", strconv.Itoa(opts.Context),
			"--parallel", "1", "-lv", "4", "-b", "4096", "-ub", "512",
			"-fa", "1", "-ctk", "q4_0", "-ctv", "q4_0", "--spec-type", "none")
	case archMinicpm5:
		// MiniCPM5-15B-A2.5B: 9.12 GB Q4_K_M does not fit 8 GB VRAM;
		// experts host-resident with a VRAM MoE cache (Qwen4 pattern),
		// q4_0 KV to keep long context affordable.
		args = append(args, "-ngl", "99", "-cmoe", "-lm", "none",
			"--moe-cache-mib", strconv.Itoa(opts.MoeCacheMiB), "-c", strconv.Itoa(opts.Context),
			"--parallel", "1", "-lv", "4",
			"-b", "4096", "-ub", "2048", "-fa", "1",
			"-ctk", "q4_0", "-ctv", "q4_0", "--spec-type", "none")
	case archZaya:
		// ZAYA1.5-8B-Diffusion: 8.8B total / 1.3B active, Q4_K_M 5.61 GB
		// fits fully in 8 GB VRAM. 131072 trained context, q4_0 KV.
		args = append(args, "-ngl", "99", "-lm", "none",
			"-c", strconv.Itoa(opts.Context),
			"--parallel", "1", "-lv", "4", "-b", "4096", "-ub", "1024",
			"-fa", "1", "-ctk", "q4_0", "-ctv", "q4_0", "--spec-type", "none")
	case archLfm2moe:
		// LFM2.5-24B-A2B: QAD-Q4_0 13.58 GB does not fit 8 GB VRAM;
		// experts host-resident with the VRAM MoE cache, 131072 context.
		args = append(args, "-ngl", "99", "-cmoe", "-lm", "none",
			"--moe-cache-mib", strconv.Itoa(opts.MoeCacheMiB), "-c", strconv.Itoa(opts.Context),
			"--parallel", "1", "-lv", "4",
			"-b", "4096", "-ub", "1024", "-fa", "1",
			"-ctk", "q4_0", "-ctv", "q4_0", "--spec-type", "none")
	default: // generic fallback (no preset uses it): no MTP assumption
		args = append(args, "--no-mmproj-offload", "-ngl", "99", "-cmoe", "-lm", "none",
			"--moe-cache-mib", strconv.Itoa(opts.MoeCacheMiB), "-c", strconv.Itoa(opts.Context),
			"--parallel", "1", "-lv", "4", "-b", "4096", "-ub", "2048",
			"-fa", "1", "-ctk", "q8_0", "-ctv", "q8_0", "--spec-type", "none")
		if opts.Ple != "" {
			args = append(args, "--ple", opts.Ple)
		}
	}
	// Deterministic sampling for coding/agentic work (E52): greedy by
	// default so terminal-bench style runs are reproducible; the server's
	// own default is temp 0.80/top-k 40/top-p 0.95/min-p 0.05. Measured on
	// known-answers: greedy and mild sampling both 9/10, no regression
	// either way. Placed before Extra so passthrough flags override them.
	args = append(args,
		"--temp", "0", "--top-k", "0", "--top-p", "1.0", "--min-p", "0.0",
		"--alias", opts.Alias, "--host", opts.Host, "--port", strconv.Itoa(opts.Port))
	args = append(args, opts.Extra...)
	return args
}

type healthResult struct {
	OK   bool
	Code int
	Body string
}

func pollHealth(ctx context.Context, client *http.Client, host string, port int) healthResult {
	url := fmt.Sprintf("http://%s:%d/health", urlHost(host), port)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return healthResult{}
	}
	resp, err := client.Do(req)
	if err != nil {
		return healthResult{}
	}
	defer func() { _ = resp.Body.Close() }()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
	return healthResult{OK: resp.StatusCode == http.StatusOK, Code: resp.StatusCode, Body: string(b)}
}

func tailFile(path string, n int) string {
	b, err := os.ReadFile(path) //nolint:gosec // path is the server log inside the state dir
	if err != nil {
		return ""
	}
	lines := strings.Split(strings.TrimRight(string(b), "\n"), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

type startOptions struct {
	ServerBin   string
	Arch        string // "qwen4" (default) | "flint"
	Preset      string // catalog preset id ("" for custom --model)
	Model       string // -m path (shard 1 for split models)
	Ple         string // --ple path, "" to omit
	Mmproj      string // --mmproj path, "" to omit
	Alias       string
	Host        string
	Port        int
	Context     int
	MoeCacheMiB int
	StateDir    string
	Timeout     time.Duration
	Extra       []string
}

// startServer launches llama-server detached (own session, log file), records
// the pidfile, then waits for /health. Returns the record once healthy.
func startServer(ctx context.Context, opts *startOptions) (*pidRecord, error) {
	if rec, err := loadPidRecord(opts.StateDir); err == nil && processAlive(rec.PID) {
		return nil, fmt.Errorf("llama-server already running (pid %d, state dir %s); run `stop` first", rec.PID, opts.StateDir)
	}

	// Refuse a busy port instead of health-polling a foreign server.
	ln, err := net.Listen("tcp", net.JoinHostPort(opts.Host, strconv.Itoa(opts.Port)))
	if err != nil {
		return nil, fmt.Errorf("cannot bind %s:%d (port busy, refusing to start): %w", opts.Host, opts.Port, err)
	}
	_ = ln.Close()

	if merr := os.MkdirAll(opts.StateDir, 0o750); merr != nil {
		return nil, merr
	}
	logPath := logFilePath(opts.StateDir)
	lf, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600) //nolint:gosec // log path is inside the operator-chosen state dir
	if err != nil {
		return nil, err
	}
	defer func() { _ = lf.Close() }()

	args := buildServerArgs(opts)
	cmd := exec.Command(opts.ServerBin, args...) //nolint:gosec // binary is operator-configured (flag/env/Nix wrapper); args are built in code
	cmd.Stdout = lf
	cmd.Stderr = lf
	cmd.Stdin = nil
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("starting %s: %w", opts.ServerBin, err)
	}
	rec := &pidRecord{
		PID:       cmd.Process.Pid,
		ServerBin: opts.ServerBin,
		Host:      opts.Host,
		Port:      opts.Port,
		Model:     opts.Model,
		Preset:    opts.Preset,
		StartedAt: time.Now().UTC(),
	}
	if err := savePidRecord(opts.StateDir, rec); err != nil {
		_ = cmd.Process.Kill()
		return nil, err
	}

	client := &http.Client{Timeout: 5 * time.Second}
	deadline := time.Now().Add(opts.Timeout)
	for {
		if !processAlive(rec.PID) {
			_ = os.Remove(pidFilePath(opts.StateDir))
			return nil, fmt.Errorf("llama-server exited during startup; last log lines (%s):\n%s", logPath, tailFile(logPath, 20))
		}
		if now := time.Now(); now.After(deadline) {
			return nil, fmt.Errorf("server did not become healthy within %s (pid %d still recorded; check %s)", opts.Timeout, rec.PID, logPath)
		}
		if h := pollHealth(ctx, client, opts.Host, opts.Port); h.OK {
			return rec, nil
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(500 * time.Millisecond):
		}
	}
}

// stopServer signals only the recorded process group (SIGTERM, then SIGKILL
// after timeout). A missing/dead record is cleaned up, not an error.
func stopServer(dir string, timeout time.Duration) (string, error) {
	rec, err := loadPidRecord(dir)
	if err != nil {
		if os.IsNotExist(err) {
			return "not running (no pidfile)", nil
		}
		return "", err
	}
	if !processAlive(rec.PID) {
		_ = os.Remove(pidFilePath(dir))
		return fmt.Sprintf("not running (stale pidfile for pid %d removed)", rec.PID), nil
	}
	if err := verifyRecordedProcess(rec); err != nil {
		return "", err
	}
	// Negative pid: the whole session/process group the manager created.
	signalGroup := func(sig syscall.Signal) {
		if err := syscall.Kill(-rec.PID, sig); err != nil {
			_ = syscall.Kill(rec.PID, sig)
		}
	}
	signalGroup(syscall.SIGTERM)
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if !processAlive(rec.PID) {
			_ = os.Remove(pidFilePath(dir))
			return fmt.Sprintf("stopped pid %d (SIGTERM)", rec.PID), nil
		}
		time.Sleep(250 * time.Millisecond)
	}
	signalGroup(syscall.SIGKILL)
	killDeadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(killDeadline) {
		if !processAlive(rec.PID) {
			_ = os.Remove(pidFilePath(dir))
			return fmt.Sprintf("stopped pid %d (SIGKILL after %s)", rec.PID, timeout), nil
		}
		time.Sleep(250 * time.Millisecond)
	}
	return "", fmt.Errorf("pid %d still alive after SIGKILL", rec.PID)
}

type statusInfo struct {
	Record  *pidRecord
	Alive   bool
	Health  healthResult
	Models  []string
	Healthy bool
}

func serverStatus(ctx context.Context, dir string) (statusInfo, error) {
	rec, err := loadPidRecord(dir)
	if err != nil {
		return statusInfo{}, err
	}
	st := statusInfo{Record: rec, Alive: processAlive(rec.PID)}
	client := &http.Client{Timeout: 5 * time.Second}
	st.Health = pollHealth(ctx, client, rec.Host, rec.Port)
	st.Healthy = st.Alive && st.Health.OK
	if st.Health.OK {
		url := fmt.Sprintf("http://%s:%d/v1/models", urlHost(rec.Host), rec.Port)
		if resp, err := client.Get(url); err == nil {
			defer func() { _ = resp.Body.Close() }()
			var payload struct {
				Data []struct {
					ID string `json:"id"`
				} `json:"data"`
			}
			if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&payload) == nil {
				for _, m := range payload.Data {
					st.Models = append(st.Models, m.ID)
				}
			}
		}
	}
	return st, nil
}
