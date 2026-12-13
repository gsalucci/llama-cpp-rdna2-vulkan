// llama-manager: download the Qwen4 model files, start/stop this repo's
// Vulkan llama-server, and print the OpenCode provider block for it.
//
// Built and installed with Nix only (nix run .#manager, nix profile install
// .#manager); the Nix wrapper sets LLAMA_SERVER_BIN to the flake's wrapped
// llama-server so the server always comes from this repo's Vulkan build.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

var version = "0.1.0"

const usage = `llama-manager — manage this repo's llama-server (Vulkan, no ROCm)

usage: llama-manager <command> [flags]

commands:
  download         fetch manifest models into the models dir if missing/stale
  start            ensure models, start llama-server detached, wait for /health
  stop             stop the recorded llama-server (SIGTERM, then SIGKILL)
  status           pidfile + process + /health + /v1/models
  opencode-config  print the OpenCode provider block (merge under "providers")
  version          print manager and llama-server versions

flags (after the command):
  --models-dir DIR   models directory (default: $LLAMA_MANAGER_MODELS_DIR,
                     /cache/models in a Medion box, else ~/.local/share/llama-manager/models)
  --state-dir DIR    pidfile + log directory (default: ~/.local/state/llama-manager)

env: LLAMA_SERVER_BIN, LLAMA_MANAGER_HF_BASE (download mirror override),
     LLAMA_MANAGER_ALLOW_X570=1 (bypass the x570 guard for small test models)

examples:
  llama-manager download
  llama-manager start                       # http://127.0.0.1:8080/v1
  llama-manager start --host 0.0.0.0        # reachable from other machines
  llama-manager start -- --api-key SECRET   # extra args after -- go to llama-server
  llama-manager stop
`

func main() {
	if len(os.Args) < 2 {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "download":
		err = cmdDownload(os.Args[2:])
	case "start":
		err = cmdStart(os.Args[2:])
	case "stop":
		err = cmdStop(os.Args[2:])
	case "status":
		err = cmdStatus(os.Args[2:])
	case "opencode-config":
		err = cmdOpencodeConfig(os.Args[2:])
	case "version":
		err = cmdVersion()
	case "-h", "--help", "help":
		fmt.Print(usage)
	default:
		fmt.Fprintf(os.Stderr, "unknown command %q\n\n%s", os.Args[1], usage)
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
}

func modelsDirFlag(fs *flag.FlagSet) *string {
	return fs.String("models-dir", "", "models directory")
}

func stateDirFlag(fs *flag.FlagSet) *string {
	return fs.String("state-dir", "", "state directory (pidfile + log)")
}

func cmdDownload(args []string) error {
	fs := flag.NewFlagSet("download", flag.ContinueOnError)
	md := modelsDirFlag(fs)
	base := fs.String("base-url", "", "HF base URL override (default: allowlisted ISTA-DASLab repo)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	dir := modelsDir(*md)
	fmt.Printf("models dir: %s\n", dir)
	_, err := ensureModels(context.Background(), dir, hfBase(*base), httpClient())
	return err
}

func cmdStart(args []string) error {
	fs := flag.NewFlagSet("start", flag.ContinueOnError)
	md := modelsDirFlag(fs)
	sd := stateDirFlag(fs)
	host := fs.String("host", defaultHost, "bind host (--host 0.0.0.0 to expose on the LAN)")
	port := fs.Int("port", defaultPort, "bind port (OpenCode default config expects 8080)")
	model := fs.String("model", "", "custom model .gguf path (default: manifest shard 1)")
	ple := fs.String("ple", "", "custom --ple path (default model only: manifest shard 2)")
	mmproj := fs.String("mmproj", "", "custom --mmproj path (default model only: manifest projector)")
	alias := fs.String("model-id", defaultAlias, "model id served at /v1/models (OpenCode model key)")
	serverBin := fs.String("llama-server", "", "llama-server binary (default: $LLAMA_SERVER_BIN or PATH)")
	base := fs.String("base-url", "", "HF base URL override")
	ctxLen := fs.Int("ctx", 65536, "context length (q8_0 KV cache; measured default for RX 6600)")
	moeCacheMiB := fs.Int("moe-cache-mib", 3072, "VRAM MoE expert cache in MiB (experts pinned in RAM with -lm none)")
	timeout := fs.Duration("timeout", 300*time.Second, "max wait for /health after launch")
	noDownload := fs.Bool("no-download", false, "require verified model files, do not download")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if err := guardHost(); err != nil {
		return err
	}
	bin, err := resolveServerBin(*serverBin)
	if err != nil {
		return err
	}
	if filepath.Base(bin) != "llama-server" && filepath.Base(bin) != "llama-server.real" {
		fmt.Fprintf(os.Stderr, "warning: server binary %q is not named llama-server; stop verification expects that name\n", bin)
	}

	opts := startOptions{
		ServerBin:   bin,
		Alias:       *alias,
		Host:        *host,
		Port:        *port,
		Context:     *ctxLen,
		MoeCacheMiB: *moeCacheMiB,
		StateDir:    stateDir(*sd),
		Timeout:     *timeout,
		Extra:       fs.Args(),
	}
	if *model != "" {
		opts.Model = *model
		opts.Ple = *ple
		opts.Mmproj = *mmproj
	} else {
		dir := modelsDir(*md)
		if *noDownload {
			paths, merr := verifiedManifestPaths(dir)
			if merr != nil {
				return merr
			}
			opts.Model = paths[shard1Name]
			opts.Ple = paths[shard2Name]
			opts.Mmproj = paths[mmprojName]
		} else {
			fmt.Printf("models dir: %s\n", dir)
			paths, merr := ensureModels(context.Background(), dir, hfBase(*base), httpClient())
			if merr != nil {
				return merr
			}
			opts.Model = paths[shard1Name]
			opts.Ple = paths[shard2Name]
			opts.Mmproj = paths[mmprojName]
		}
		if *ple != "" {
			opts.Ple = *ple
		}
		if *mmproj != "" {
			opts.Mmproj = *mmproj
		}
	}

	rec, err := startServer(context.Background(), &opts)
	if err != nil {
		return err
	}
	fmt.Printf("llama-server running: pid=%d log=%s\n", rec.PID, logFilePath(opts.StateDir))
	fmt.Printf("API: %s (OpenAI-compatible: /v1/chat/completions, /v1/models)\n", baseURL(*host, *port))
	fmt.Printf("OpenCode: run `llama-manager opencode-config --host %s --port %d` and merge the block into opencode.json\n", *host, *port)
	return nil
}

func cmdStop(args []string) error {
	fs := flag.NewFlagSet("stop", flag.ContinueOnError)
	sd := stateDirFlag(fs)
	timeout := fs.Duration("timeout", 30*time.Second, "grace period after SIGTERM before SIGKILL")
	if err := fs.Parse(args); err != nil {
		return err
	}
	msg, err := stopServer(stateDir(*sd), *timeout)
	if err != nil {
		return err
	}
	fmt.Println(msg)
	return nil
}

func cmdStatus(args []string) error {
	fs := flag.NewFlagSet("status", flag.ContinueOnError)
	sd := stateDirFlag(fs)
	if err := fs.Parse(args); err != nil {
		return err
	}
	st, err := serverStatus(context.Background(), stateDir(*sd))
	if err != nil {
		if os.IsNotExist(err) {
			fmt.Println("not running (no pidfile)")
			os.Exit(1)
		}
		return err
	}
	r := st.Record
	fmt.Printf("pid=%d alive=%v healthy=%v host=%s port=%d model=%s started=%s\n",
		r.PID, st.Alive, st.Healthy, r.Host, r.Port, filepath.Base(r.Model), r.StartedAt.Format(time.RFC3339))
	fmt.Printf("/health: code=%d body=%q\n", st.Health.Code, st.Health.Body)
	if len(st.Models) > 0 {
		fmt.Printf("/v1/models: %v\n", st.Models)
	}
	if !st.Healthy {
		os.Exit(1)
	}
	return nil
}

func cmdOpencodeConfig(args []string) error {
	fs := flag.NewFlagSet("opencode-config", flag.ContinueOnError)
	host := fs.String("host", defaultHost, "host OpenCode should dial")
	port := fs.Int("port", defaultPort, "server port")
	alias := fs.String("model-id", defaultAlias, "model id (must match --model-id used at start)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	s, err := opencodeProvider(*host, *port, *alias)
	if err != nil {
		return err
	}
	fmt.Println(s)
	return nil
}

func cmdVersion() error {
	fmt.Printf("llama-manager %s\n", version)
	if bin, err := resolveServerBin(""); err == nil {
		fmt.Printf("llama-server: %s\n", bin)
	} else {
		fmt.Printf("llama-server: not found (%v)\n", err)
	}
	return nil
}
