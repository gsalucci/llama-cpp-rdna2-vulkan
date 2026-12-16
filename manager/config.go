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

// opencodeProvider renders the provider block to merge into the top-level
// "providers" object of opencode.json (format verified against the installed
// OpenCode v2 config: package aisdk:@ai-sdk/openai-compatible, settings.baseURL).
func opencodeProvider(bindHost string, port int, alias, display, providerKey string, ctxLen int) (string, error) {
	provider := map[string]any{
		providerKey: map[string]any{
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
		},
	}
	b, err := json.MarshalIndent(provider, "", "  ")
	if err != nil {
		return "", err
	}
	return string(b), nil
}
