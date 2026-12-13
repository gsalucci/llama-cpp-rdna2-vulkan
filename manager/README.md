# llama-manager

Go control app for this repo's Vulkan `llama-server`. It downloads the Qwen4
model files when they are missing or stale, starts `llama-server` detached
with the shipping plan flags, waits until the API is healthy, reports status,
and stops only the server it started. Everything is installed **with Nix
only** — the Nix wrapper wires `LLAMA_SERVER_BIN` to this flake's wrapped
Vulkan build, so the server always comes from this repo.

## Install (Nix only)

```bash
# run without installing
nix run .#manager -- start

# or install to the user profile
nix profile install .#manager
llama-manager start
```

`nix build .#manager` also works. `.#llama-manager-bin` is the bare Go binary
(no server wired in; `LLAMA_SERVER_BIN` then decides what runs).

Requirements follow MISSION.md: run this where the model may run (Medion box
or the RX 6600 target), never on x570 — the app refuses to start a server on
host `skem-pc` unless `LLAMA_MANAGER_ALLOW_X570=1` (for small test models).
No ROCm anywhere: the manager has no GPU code and the server is the flake's
Vulkan-only wrapped build. Downloads come only from the allowlisted
Hugging Face repo `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF`.

## Usage

```bash
llama-manager download                 # fetch missing/stale models, verify SHA-256
llama-manager start                    # ensure models, start, wait for /health
llama-manager start --host 0.0.0.0     # expose on the LAN (default 127.0.0.1)
llama-manager status                   # pid + /health + /v1/models
llama-manager stop                     # SIGTERM the recorded group, SIGKILL after 30s
llama-manager opencode-config          # print the OpenCode provider block
llama-manager start -- --api-key SEKRET  # extra args after -- go to llama-server
```

Defaults are built for the existing OpenCode setup: port `8080`, model id
`qwen4-35b-a3b`, context `131072`.

### OpenCode

`llama-manager start` serves the OpenAI-compatible API at
`http://127.0.0.1:8080/v1` (`/v1/chat/completions`, `/v1/models`).
Merge `llama-manager opencode-config` output under the top-level
`"providers"` object in `opencode.json` (the local config already carries an
equivalent `llama-rdna2` block pointing at 127.0.0.1:8080). If OpenCode runs
on another machine, start with `--host 0.0.0.0` and use that host's address
with `opencode-config --host <addr>`.

### Models

`download` verifies size + SHA-256 against the manifest in `manager/manifest.go`
(same values as `harness/fetch-model.sh`), resumes partial downloads, and
re-downloads stale files:

| file | role |
|---|---|
| `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` | model shard 1 (`-m`) |
| `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf` | n-gram table (`--ple`) |
| `mmproj-Qwen4-35B-A3B-BF16.gguf` | vision projector (`--mmproj`) |

Models dir resolution: `--models-dir`, `$LLAMA_MANAGER_MODELS_DIR`,
`/cache/models` when `/cache` exists (Medion boxes persist it), else
`~/.local/share/llama-manager/models`. State (pidfile + log) defaults to
`~/.local/state/llama-manager` (`--state-dir` / `$LLAMA_MANAGER_STATE_DIR`).

Server flags (measured on an RX 6600, 2026-12-13 — see rdna2/EVIDENCE.md
E41): all dense weights on GPU (`-ngl 99`), experts host-resident and pinned
in RAM (`-cmoe -lm none`, ~14 GiB RAM) with a 3072 MiB VRAM MoE expert cache
(`--moe-cache-mib`, hot experts uploaded over PCIe on miss), q8_0 KV cache
at context 65536 (`--ctx`), flash attention, and `--spec-type draft-mtp`.
Measured generation ~30 tok/s and long-prompt prefill ~295 tok/s, versus
~5 tok/s for the previous `-ngl 42 -cmoe -c 131072` split on the same card.
Tune per machine with `llama-manager start --ctx 131072 --moe-cache-mib 2048`
or passthrough args after `--` (e.g. `-- -lm mmap` on machines with little
RAM — pinned experts need ~14 GiB; pageable mmap uploads are slower but
still measured above 20 tok/s here).

### Custom model

`llama-manager start --model path/to/model.gguf` runs your own GGUF instead
of the manifest (no auto-download); add `--ple` / `--mmproj` explicitly if
needed. `--no-download` requires the verified manifest files to already exist.

## Safety

- `stop` signals only the process group recorded in the pidfile, after
  verifying `/proc/<pid>/cmdline` is the recorded `llama-server` with the
  recorded model. A foreign `llama-server` (e.g. llama-swap's) is never
  touched; a stale pidfile is cleaned up, a mismatched one is refused.
- `start` refuses a busy port instead of health-polling someone else's server,
  and refuses to double-start.
- Log: `<state-dir>/llama-server.log` (`llama-manager logs` does not exist;
  `tail` the file).

## Develop

Stdlib only, zero dependencies:

```bash
go test ./...
```

### CI

Modeled on the feralos project's CI (one gate script mirrored by the
workflow, blocking secret/shellcheck scans, warn-only govulncheck):

- `.github/workflows/ci.yml` — four jobs: `gate` (full gate in a
  `nixos/nix` container), `shellcheck` (standalone, Alpine),
  `docs` (standalone link/path check), `nix` (builds
  `.#llama-manager-bin`, the hermetic smoke check and the full wrapped
  `.#manager`).
- `ci/ci.sh` — the gate: gofmt, `go vet`, golangci-lint (v2 config in
  `manager/.golangci.yml`), `go test -race` with a coverage floor
  (`COVERAGE_MIN`, default 70%), builds + smoke, govulncheck (warning
  only), gitleaks secret scan (blocking, scoped to this project's paths),
  ShellCheck, docs check, actionlint. Tools come from the flake-locked
  nixpkgs via `nix shell --inputs-from .` — the same pin source as the
  packages. Run it locally (Linux + nix, or host tools with
  golangci-lint v2):

  ```bash
  bash ci/ci.sh
  ```

- `.githooks/pre-commit` — fast local subset (gofmt/vet/test/shellcheck);
  install with `git config core.hooksPath .githooks`.

Note: CI runs on GitHub-hosted runners; inside CI the gate itself fetches
only through the pinned nixpkgs (flake.lock) and the `nixos/nix`/`alpine`
images, matching this repo's download allowlist for everything the gate
controls.
