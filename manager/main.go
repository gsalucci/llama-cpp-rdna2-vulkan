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
  models           list presets (id, arch, size, downloaded?)
  download         fetch preset models into the models dir if missing/stale
  start            ensure models, start llama-server detached, wait for /health
  stop             stop the recorded llama-server (SIGTERM, then SIGKILL)
  status           pidfile + process + /health + /v1/models
  opencode-config  print the OpenCode provider block (merge under "providers")
  opencode-install merge the provider block into opencode.json automatically
  version          print manager and llama-server versions

flags (after the command):
  --preset ID        model preset (see 'models' command; default ista-qwen4-iq2s)
  --models-dir DIR   models directory (default: $LLAMA_MANAGER_MODELS_DIR,
                     /cache/models in a Medion box, else ~/.local/share/llama-manager/models)
  --state-dir DIR    pidfile + log directory (default: ~/.local/state/llama-manager)

env: LLAMA_SERVER_BIN, LLAMA_MANAGER_HF_BASE (download base override),
     LLAMA_MANAGER_MODELS_DIR, LLAMA_MANAGER_STATE_DIR

examples:
  llama-manager models
  llama-manager download --preset unsloth-flint-iq2xxs
  llama-manager download --all
  llama-manager start --preset ista-qwen4-iq2s   # http://127.0.0.1:8080/v1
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
	case "models":
		err = cmdModels(os.Args[2:])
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
	case "opencode-install":
		err = cmdOpencodeInstall(os.Args[2:])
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

func orDefault(v, def int) int {
	if v == 0 {
		return def
	}
	return v
}

// ensurePresetDir downloads/verifies one preset into its subdir.
func ensurePresetDir(modelsRoot string, p *modelPreset, baseOverride string) error {
	dir := presetDir(modelsRoot, p)
	_, err := ensureModels(context.Background(), dir, p, baseOverride, httpClient())
	return err
}

func cmdModels(args []string) error {
	fs := flag.NewFlagSet("models", flag.ContinueOnError)
	md := modelsDirFlag(fs)
	if err := fs.Parse(args); err != nil {
		return err
	}
	root := modelsDir(*md)
	for i := range modelCatalog {
		p := &modelCatalog[i]
		state := "missing"
		complete := true
		for _, f := range p.Files {
			fi, err := os.Stat(filepath.Join(presetDir(root, p), f.Name))
			if err != nil || fi.Size() != f.Size {
				complete = false
				break
			}
		}
		if complete {
			state = "present (size ok, hash unverified)"
		}
		def := ""
		if p.ID == defaultPresetID {
			def = " (default)"
		}
		fmt.Printf("%s%s\n  %-28s arch=%s alias=%s size=%.1f GiB  %s\n", p.ID, def, p.Display, p.Arch, p.Alias, float64(p.totalSize())/(1<<30), state)
	}
	return nil
}

func cmdDownload(args []string) error {
	fs := flag.NewFlagSet("download", flag.ContinueOnError)
	md := modelsDirFlag(fs)
	presetID := fs.String("preset", "", "preset id (default: "+defaultPresetID+")")
	all := fs.Bool("all", false, "download every preset")
	base := fs.String("base-url", "", "HF base URL override (default: preset repo)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	root := modelsDir(*md)
	fmt.Printf("models dir: %s\n", root)
	if *all {
		for i := range modelCatalog {
			p := &modelCatalog[i]
			fmt.Printf("== preset %s\n", p.ID)
			if err := ensurePresetDir(root, p, hfBase(*base)); err != nil {
				return err
			}
		}
		return nil
	}
	id := *presetID
	if id == "" {
		id = defaultPresetID
	}
	p, err := presetByID(id)
	if err != nil {
		return err
	}
	return ensurePresetDir(root, p, hfBase(*base))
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
	presetID := fs.String("preset", "", "preset id (default: "+defaultPresetID+"; see `models`)")
	alias := fs.String("model-id", "", "model id served at /v1/models (default: preset alias)")
	serverBin := fs.String("llama-server", "", "llama-server binary (default: $LLAMA_SERVER_BIN or PATH)")
	base := fs.String("base-url", "", "HF base URL override (default: preset repo)")
	ctxLen := fs.Int("ctx", 0, "context length (0 = preset default)")
	moeCacheMiB := fs.Int("moe-cache-mib", 0, "VRAM MoE expert cache in MiB (0 = preset default)")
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
		Host:        *host,
		Port:        *port,
		Context:     orDefault(*ctxLen, 65536),
		MoeCacheMiB: orDefault(*moeCacheMiB, 3072),
		StateDir:    stateDir(*sd),
		Timeout:     *timeout,
		Extra:       fs.Args(),
	}
	if *alias != "" {
		opts.Alias = *alias
	} else {
		opts.Alias = defaultAlias
	}
	if *model != "" {
		// Custom model path: generic qwen4-style MoE cache flags.
		opts.Arch = archQwen4
		opts.Model = *model
		opts.Ple = *ple
		opts.Mmproj = *mmproj
	} else {
		id := *presetID
		if id == "" {
			id = defaultPresetID
		}
		preset, perr := presetByID(id)
		if perr != nil {
			return perr
		}
		opts.Arch = preset.Arch
		opts.Preset = preset.ID
		if *alias == "" {
			opts.Alias = preset.Alias
		}
		if *ctxLen == 0 {
			opts.Context = preset.Ctx
		}
		if *moeCacheMiB == 0 {
			opts.MoeCacheMiB = preset.MoeCache
		}
		dir := presetDir(modelsDir(*md), preset)
		var paths map[string]string
		if *noDownload {
			var merr error
			paths, merr = verifiedManifestPaths(dir, preset)
			if merr != nil {
				return merr
			}
		} else {
			fmt.Printf("models dir: %s\n", dir)
			var merr error
			paths, merr = ensureModels(context.Background(), dir, preset, hfBase(*base), httpClient())
			if merr != nil {
				return merr
			}
		}
		opts.Model = paths[preset.Main]
		if preset.Ple != "" {
			opts.Ple = paths[preset.Ple]
		}
		if preset.Mmproj != "" {
			opts.Mmproj = paths[preset.Mmproj]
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

func resolveProvider(presetID, aliasF string, ctxF int) (*modelPreset, string, int, error) {
	id := presetID
	if id == "" {
		id = defaultPresetID
	}
	preset, err := presetByID(id)
	if err != nil {
		return nil, "", 0, err
	}
	alias := aliasF
	if alias == "" {
		alias = preset.Alias
	}
	return preset, alias, orDefault(ctxF, preset.Ctx), nil
}

func providerKeyFor(p *modelPreset) string {
	if p.Arch == archQwen4 {
		return "llama-rdna2"
	}
	return p.ID
}

func cmdOpencodeConfig(args []string) error {
	fs := flag.NewFlagSet("opencode-config", flag.ContinueOnError)
	host := fs.String("host", defaultHost, "host OpenCode should dial")
	port := fs.Int("port", defaultPort, "server port")
	presetID := fs.String("preset", "", "preset id (default: "+defaultPresetID+")")
	alias := fs.String("model-id", "", "model id (default: preset alias; must match start)")
	ctxLen := fs.Int("ctx", 0, "context limit to advertise (0 = preset default)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	preset, a, ctx, err := resolveProvider(*presetID, *alias, *ctxLen)
	if err != nil {
		return err
	}
	s, err := opencodeProvider(*host, *port, a, preset.Display, providerKeyFor(preset), ctx)
	if err != nil {
		return err
	}
	fmt.Println(s)
	return nil
}

func cmdOpencodeInstall(args []string) error {
	fs := flag.NewFlagSet("opencode-install", flag.ContinueOnError)
	cfgPath := fs.String("config", "", "opencode.json path (default: $XDG_CONFIG_HOME/opencode/ or ~/.config/opencode/)")
	host := fs.String("host", defaultHost, "host OpenCode should dial")
	port := fs.Int("port", defaultPort, "server port")
	presetID := fs.String("preset", "", "preset id (default: "+defaultPresetID+")")
	alias := fs.String("model-id", "", "model id (default: preset alias; must match start)")
	ctxLen := fs.Int("ctx", 0, "context limit to advertise (0 = preset default)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	preset, a, ctx, err := resolveProvider(*presetID, *alias, *ctxLen)
	if err != nil {
		return err
	}
	path := *cfgPath
	if path == "" {
		path = defaultOpencodeConfigPath()
	}
	_, statErr := os.Stat(path)
	inner := providerInner(*host, *port, a, preset.Display, ctx)
	if err := installOpencodeProvider(path, providerKeyFor(preset), inner); err != nil {
		return err
	}
	fmt.Printf("installed provider %q (model %s, baseURL %s) into %s\n", providerKeyFor(preset), a, baseURL(*host, *port), path)
	if statErr == nil {
		fmt.Printf("previous file backed up to %s.bak\n", path)
	}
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
