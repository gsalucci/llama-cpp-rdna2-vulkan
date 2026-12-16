package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
)

// Owner directive 2026-12-13 (repository AGENTS.md): the speed goal lifts
// the Medion-only / x570 restrictions — the model may run on any local
// hardware. guardHost therefore no longer refuses any host; it remains as a
// documented no-op seam for future policy.
const allowX570Env = "LLAMA_MANAGER_ALLOW_X570"

const (
	defaultHost = "127.0.0.1"
	defaultPort = 8080
)

func guardHost() error {
	// Superseded by the 2026-12-13 owner directive; see AGENTS.md.
	_ = os.Getenv(allowX570Env)
	return nil
}

func dirExists(p string) bool {
	fi, err := os.Stat(p)
	return err == nil && fi.IsDir()
}

func homeDir() string {
	h, _ := os.UserHomeDir()
	return h
}

// resolveModelsDir picks the model directory: CLI flag, then env, then
// /cache/models when a /cache dir exists (Medion boxes persist it across calls),
// then $XDG_DATA_HOME/llama-manager/models.
func resolveModelsDir(cliFlag, envVal string, cacheExists bool, xdgData, home string) string {
	switch {
	case cliFlag != "":
		return cliFlag
	case envVal != "":
		return envVal
	case cacheExists:
		return "/cache/models"
	case xdgData != "":
		return filepath.Join(xdgData, "llama-manager", "models")
	default:
		return filepath.Join(home, ".local", "share", "llama-manager", "models")
	}
}

func modelsDir(cliFlag string) string {
	return resolveModelsDir(cliFlag, os.Getenv("LLAMA_MANAGER_MODELS_DIR"), dirExists("/cache"), os.Getenv("XDG_DATA_HOME"), homeDir())
}

// resolveStateDir picks the state directory (pidfile + server log): CLI flag,
// then env, then $XDG_STATE_HOME/llama-manager, then ~/.local/state/llama-manager.
func resolveStateDir(cliFlag, envVal, xdgState, home string) string {
	switch {
	case cliFlag != "":
		return cliFlag
	case envVal != "":
		return envVal
	case xdgState != "":
		return filepath.Join(xdgState, "llama-manager")
	default:
		return filepath.Join(home, ".local", "state", "llama-manager")
	}
}

func stateDir(cliFlag string) string {
	return resolveStateDir(cliFlag, os.Getenv("LLAMA_MANAGER_STATE_DIR"), os.Getenv("XDG_STATE_HOME"), homeDir())
}

// hfBase returns the download base override (flag, then env); empty means
// "use the preset's own repo base" (see resolveBase).
func hfBase(cliFlag string) string {
	if cliFlag != "" {
		return cliFlag
	}
	return os.Getenv("LLAMA_MANAGER_HF_BASE")
}

// urlHost maps a bind host to the URL host a local client should dial.
func urlHost(bindHost string) string {
	if bindHost == "" || bindHost == "0.0.0.0" || bindHost == "::" {
		return defaultHost
	}
	return bindHost
}

func baseURL(bindHost string, port int) string {
	return fmt.Sprintf("http://%s:%d/v1", urlHost(bindHost), port)
}

func providerInner(bindHost string, port int, alias, display string, ctxLen int) map[string]any {
	return map[string]any{
		"name":    "llama.cpp RDNA2 (RX 6600)",
		"package": "aisdk:@ai-sdk/openai-compatible",
		"settings": map[string]any{
			"baseURL": baseURL(bindHost, port),
		},
		"models": map[string]any{
			alias: map[string]any{
				"name": display,
				"capabilities": map[string]any{
					"tools":  true,
					"input":  []string{"text", "image"},
					"output": []string{"text"},
				},
				"limit": map[string]any{
					"context": ctxLen,
					"output":  8192,
				},
			},
		},
	}
}

// opencodeProvider renders the provider block to merge into the top-level
// "providers" object of opencode.json (format verified against the installed
// OpenCode v2 config: package aisdk:@ai-sdk/openai-compatible, settings.baseURL).
func opencodeProvider(bindHost string, port int, alias, display, providerKey string, ctxLen int) (string, error) {
	provider := map[string]any{
		providerKey: providerInner(bindHost, port, alias, display, ctxLen),
	}
	b, err := json.MarshalIndent(provider, "", "  ")
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// defaultOpencodeConfigPath resolves opencode.json: $XDG_CONFIG_HOME/opencode/
// opencode.json, else ~/.config/opencode/opencode.json.
func defaultOpencodeConfigPath() string {
	if x := os.Getenv("XDG_CONFIG_HOME"); x != "" {
		return filepath.Join(x, "opencode", "opencode.json")
	}
	return filepath.Join(homeDir(), ".config", "opencode", "opencode.json")
}

// installOpencodeProvider merges one provider entry into the opencode config
// at path: other top-level keys and providers are preserved, the previous
// file is copied to path+".bak", and the write is atomic (temp + rename in
// the same directory). A missing file is created; invalid JSON is an error
// and leaves the file untouched. Idempotent for the same input.
func installOpencodeProvider(path, providerKey string, inner map[string]any) error {
	data, err := os.ReadFile(path) //nolint:gosec // path is the operator-chosen opencode config location
	exists := err == nil
	root := map[string]any{}
	if exists {
		if jerr := json.Unmarshal(data, &root); jerr != nil {
			return fmt.Errorf("parsing %s: %w (file untouched)", path, jerr)
		}
		if root == nil {
			root = map[string]any{}
		}
	} else if !os.IsNotExist(err) {
		return err
	}
	providers, _ := root["providers"].(map[string]any)
	if providers == nil {
		providers = map[string]any{}
	}
	providers[providerKey] = inner
	root["providers"] = providers

	out, err := json.MarshalIndent(root, "", "  ")
	if err != nil {
		return err
	}
	out = append(out, '\n')

	dir := filepath.Dir(path)
	if merr := os.MkdirAll(dir, 0o750); merr != nil {
		return merr
	}
	if exists {
		if berr := os.WriteFile(path+".bak", data, 0o600); berr != nil { //nolint:gosec // backup sits next to the operator-chosen config path
			return fmt.Errorf("backing up %s: %w", path, berr)
		}
	}
	tmp, err := os.CreateTemp(dir, ".opencode-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	defer func() { _ = os.Remove(tmpName) }() // temp file created by us in the target dir; gone after rename
	if _, err := tmp.Write(out); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Chmod(tmpName, 0o600); err != nil {
		return err
	}
	return os.Rename(tmpName, path)
}
