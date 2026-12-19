# llama-manager

Go control app for this repo's Vulkan `llama-server`. It downloads model
presets (multi-model catalog, see below) when they are missing or stale,
starts `llama-server` detached with per-arch tuned flags, waits until the
API is healthy, reports status, and stops only the server it started.
Everything is installed **with Nix only** — the Nix wrapper wires
`LLAMA_SERVER_BIN` to this flake's wrapped Vulkan build, so the server
always comes from this repo.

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

No ROCm anywhere: the manager has no GPU code and the server is the flake's
Vulkan-only wrapped build. Downloads come from each preset's own Hugging
Face repo (catalog in `manager/manifest.go`, hashes verified against the
HF API metadata recorded there). The 2026-12-13 owner directive
(repository `AGENTS.md`) lifts the Medion-only restriction: the model may
run on any local hardware — which is how the defaults below were measured
(RX 6600, 32 GiB RAM, 2026-12-15/16).

## Usage

```bash
llama-manager models                   # list presets (present/missing)
llama-manager download                 # fetch the default preset, verify SHA-256
llama-manager download --all           # fetch every preset
llama-manager start                    # ensure models, start, wait for /health
llama-manager start --preset ista-qwen4-iq2s
llama-manager start --host 0.0.0.0     # expose on the LAN (default 127.0.0.1)
llama-manager status                   # pid + /health + /v1/models
llama-manager stop                     # SIGTERM the recorded group, SIGKILL after 30s
llama-manager opencode-config          # print the OpenCode provider block
llama-manager start -- --api-key SEKRET  # extra args after -- go to llama-server
```

Defaults are built for the existing OpenCode setup: port `8080`, context
`65536`, model id from the preset (`ling-3.0-tiny` for the default preset).

### OpenCode

`llama-manager start` serves the OpenAI-compatible API at
`http://127.0.0.1:8080/v1` (`/v1/chat/completions`, `/v1/models`).
Merge `llama-manager opencode-config` output under the top-level
`"providers"` object in `opencode.json` (the local config already carries an
equivalent `llama-rdna2` block pointing at 127.0.0.1:8080). If OpenCode runs
on another machine, start with `--host 0.0.0.0` and use that host's address
with `opencode-config --host <addr>`.

### Models

`download` verifies size + SHA-256 against the catalog in
`manager/manifest.go`, resumes partial downloads, and re-downloads stale
files. Each preset downloads into `<models-dir>/<preset-id>/`:

| preset | arch | contents | size |
|---|---|---|---|
| `ling-3.0-tiny-q4km` (default) | bailing3 | Ling-3.0-tiny Q4_K_M (single file) | 4.5 GiB |
| `unsloth-flint-iq2xxs` | flint | Flint-v1.1 UD-IQ2_XXS (single file) | 11.1 GiB |
| `ista-qwen4-iq2s` | qwen4 | ISTA IQ2_S shard1 + n-gram Q8 (`--ple`) + mmproj | 33.6 GiB |
| `ukisai-qwen4-iq2xxs` | qwen4 | Swift IQ2_XXS split shards + mmproj | 22.6 GiB |
| `tiel-coder-q3xl` | qwen35moe | Tiel-Coder Q3_K_XL MTP (single file) | 16.1 GiB |
| `minicpm5-15b-a2.5b-q4km` | minicpm5 | MiniCPM5 Q4_K_M (single file) | 8.5 GiB |
| `zaya1.5-8b-diffusion-q4km` | zaya | ZAYA1.5-8B-Diffusion Q4_K_M (single file) | 5.2 GiB |
| `lfm2.5-24b-a2b-qad-q4` | lfm2moe | LFM2.5-24B-A2B QAD-Q4_0 (single file) | 12.6 GiB |

Models dir resolution: `--models-dir`, `$LLAMA_MANAGER_MODELS_DIR`,
`/cache/models` when `/cache` exists (Medion boxes persist it), else
`~/.local/share/llama-manager/models`. State (pidfile + log) defaults to
`~/.local/state/llama-manager` (`--state-dir` / `$LLAMA_MANAGER_STATE_DIR`).

Server flags per arch (measured on an RX 6600, 2026-12-13/16 — see
rdna2/EVIDENCE.md E41/E43): all dense weights on GPU (`-ngl 99`), experts
host-resident and pinned in RAM (`-lm none`) with a VRAM MoE expert cache
(hot experts uploaded over PCIe on miss). qwen4: cache 3072 MiB, q8_0 KV,
context 65536, `--spec-type draft-mtp` (~33–34 tok/s measured; the former
IQ3_XXS preset measured ~30). flint: `-ncmoe 49`, cache 4096 MiB,
cpu-share 0 (all misses uploaded — the recipe's 0.95 measured 2× slower
here), f16 KV, ngram-map-k speculation (~35 tok/s short, ~34 long-gen,
340 tok/s long prefill).
Tune per machine with `llama-manager start --ctx 131072 --moe-cache-mib 2048`
or passthrough args after `--` (e.g. `-- -lm mmap` on machines with little
RAM — pinned experts need ~14–27 GiB depending on preset).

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
