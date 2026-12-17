# Guide: Qwen4-35B-A3B on RX 6600 — model, memory, speed, manager

Operational document written 2026-12-13 following the owner's "at least
20 tok/s, usable" directive (see AGENTS.md), updated 2026-12-16 for the
multi-model manager. All speed numbers below are **measurements on this
machine** (RX 6600 8 GB, Ryzen 7 5700X, 32 GB RAM), not projections.
The original plan's historical numbers (RX 6600 never measured back then)
remain in `rdna2/EVIDENCE.md` (E30/E32/E37–E44).

## TL;DR

| | before (shipping flags) | now (manager defaults) |
|---|---|---|
| Generation | 5.0 tok/s | **~30 tok/s** (real long session: 24–25) |
| Prefill (long prompt) | ~6–190 tok/s depending on case | **229–295 tok/s** |
| Context | 131072 (f16) | **65536** (q8_0 KV) |
| Server | — | `llama-manager start` → `http://127.0.0.1:8080/v1` |

> **Update 2026-12-16 (E43):** the manager is now multi-model
> (presets `ista-qwen4-iq2s`, `ukisai-qwen4-iq2xxs`,
> `unsloth-flint-iq2xxs`), all at Q2-class compression. The default is
> now **Flint** (~34–35 tok/s measured, adapted recipe: cpu-share 0,
> cache 4096 MiB). Inkling 2 Mini was tried and removed (17.5 tok/s
> measured, looped compute-bound without MTP): do not retry it, see
> `rdna2/MODELS.md`. The sections below describe the Qwen4
> configuration in detail (still valid for the two Qwen4 presets);
> model scores and comparisons live in `rdna2/MODELS.md`.

## 1. The model

**Qwen4-35B-A3B**: 35 billion total parameters, **~3 billion active per
token** (A3B = Active 3B). It is a Mixture of Experts (MoE): most
parameters sleep, and each token wakes only a small part.

Architecture (from the GGUF headers; full plan in `rdna2/memplan.md`):

- 40 trunk layers + 1 MTP layer (multi-token prediction for speculative
  decoding), hidden size 2048
- **30 Gated DeltaNet layers** — linear recurrent attention: their state
  is fixed (63 MiB total) and does not grow with context length
- **10 sparse-attention layers** (every fourth): 16 query heads, only
  2 KV heads of 256 dimensions, with a "lightning indexer" selecting the
  2048 most relevant positions and 4× KV compression
- **MoE**: per layer 256 experts, the router picks **8 per token**
  (+1 always-on shared expert), expert width 512
  (gate/up/down matrices 2048×512)
- 4-stream hyper-connections; trained context 1,048,576 tokens
- Vocabulary ~248k tokens (BF16 token embedding ≈ 0.55B parameters)

Counting: per layer the experts are 256 × 3 × 2048 × 512 ≈ **805M
parameters**; ×40 layers ≈ **32.2B** — nearly all of the 35B sit in
sleeping experts. The rest: shared expert (~0.13B), dense
attention/recurrent parts (~1.5–2B), embedding ~0.55B. Active per token:
8/256 of the experts (~1.0B) + shared + dense ≈ **3B** ✓ consistent
with the A3B name.

Not model parameters, instead: the **n-gram table** (21.7 GB in Q8_0,
lookup of frequent patterns used by `--ple`/speculation) and the
**vision projector** mmproj BF16 (0.9 GB, separate image encoder).

Quantization: the shard1 file is 15.5 GB because the RCO quantization is
mixed per-tensor at **~3.25 bits/weight** (IQ2/IQ3/Q4/Q5/Q6 depending on
the tensor; full plan in `tensor-allocation/` on the HF repo):
35e9 × 3.25 bit ≈ 14.2 GB + BF16 embedding ≈ **14.46 GiB of tensor data**
in the 15.5 GB file. The IQ3_XXS label is the average class of the mix.
(Current manager presets use Q2-class quantizations — IQ2_S / IQ2_XXS —
same RCO family, roughly 13.4 GB and 11.9 GB shard1 files.)

## 2. Context: how much you have

Current manager configuration: **65,536 tokens** total (prompt + reply
together; a single slot `--parallel 1`). The model is trained up to
1,048,576 tokens, but the practical limit is VRAM:

- KV cost per token (attention layers + indexer): 25,600 B in f16,
  **16,000 B in q8_0** (current choice: q8_0 KV, indexer stays f16)
- At 65,536 tokens in q8_0: ~1.0 GB of VRAM. At 131,072: ~2.1 GB.

| Context | q8_0 KV | Measured generation | Notes |
|---|---|---|---|
| 32,768 | ~0.5 GB | ~33 tok/s | maximum speed |
| **65,536 (default)** | ~1.0 GB | **~30 tok/s** | chosen compromise |
| 131,072 | ~2.1 GB | 25–29 tok/s | expert cache at 2048 MiB |

From a real session (long context, ~14.6k prompt tokens already in):
23.8–25.5 tok/s — growing KV removes VRAM from the expert cache and
adds reads per token. To change: `llama-manager start --ctx 131072 --moe-cache-mib 2048`.

## 3. Memory map: SSD, RAM, VRAM

| Where | What | How much | Notes |
|---|---|---|---|
| **SSD** | GGUF files (shard1 15.5 GB, ngram 21.7 GB, mmproj 0.9 GB) | 38 GB on disk | the warehouse; read once at startup |
| **Host RAM** | pinned experts (`-lm none`) | ~14 GB | copied from SSD at startup, pages locked (`mlock`) |
| **RAM (page cache)** | n-gram table pages | ~0.5 GB resident | fault-in on demand from SSD |
| **VRAM** | dense weights 1.81 GB + expert cache 3.0 GB + KV ~1.0 GB + buffers ~0.6 GB | ~7.4–8.1 GB measured | + ~1.7 GB of desktop |
| **VRAM (rest)** | — | — | cold experts stay in host RAM |

Direct answers to the usual questions:

- **SSD offload?** At rest, yes: all weights live as files on SSD. At
  startup the experts are read from SSD **once** and pinned in RAM; from
  then on cache misses rise from RAM, not from disk. The n-gram table
  (21.7 GB) instead stays mmap'd on SSD and pages only what is needed
  (~0.5 GB resident measured).
- **RAM beyond VRAM?** Yes, it is the heart of the configuration:
  ~14 GB of pinned experts in host RAM. Without enough RAM, fall back to
  `-lm mmap` (pageable uploads are slower but were still measured above
  20 tok/s here: 23.4).
- **GTT/driver fallback**: with full offload `-ngl 99` and no cache
  (11.6 tok/s measured) the 15.5 GB of weights split between VRAM and
  GTT (host RAM mapped by the GPU): all traffic crosses PCIe.

## 4. Why it is fast: the MoE expert cache

Per token the engine must read ~2.2 GB: 1.81 GB of dense weights
(always active) + ~0.37 GB of chosen experts (8 per layer × 41 layers).
Two properties make a small cache sufficient:

1. **Sparsity**: only 8 of 256 experts per layer are touched per step;
2. **Locality (Zipf)**: the same experts return token after token. A
   3072 MiB VRAM cache covers nearly all hot accesses.

Mechanics (implementation in `src/llama-moe-cache.cpp`, docs in
`docs/moe-cache.md` — the Strata-style mechanism already merged upstream;
no local Strata copy exists on this machine):

- **Hit**: expert matmul directly from VRAM, no transfer
- **Miss**: the expert uploads from pinned RAM over PCIe 4.0
  (x8, ~16 GB/s), evicts the coldest entry, then computes on GPU.
  With `--moe-cache-cpu-share 0` (our default) misses are never computed
  on CPU: measured slower (share 0.95 → 16 tok/s) because pinned-RAM
  uploads already saturate the link
- **Prefill** (batches > 32 tokens): the cache is bypassed, experts
  needed by the batch are uploaded per batch (pipelined) — which is why
  long prefill measures 229–295 tok/s

Before (shipping flags `-ngl 42 -cmoe`): experts were *computed* on CPU
from mmap — 180 ms/token of experts alone, bound by processor compute
(E32), 5.0 tok/s total measured on this machine.

Around the cache also matter:

- **q8_0 KV**: halves KV traffic and VRAM vs f16, freeing VRAM for the
  expert cache (+25% measured: 11.6 → 14.6 tok/s alone)
- **Flash attention** (`-fa 1`): +4% measured
- **MTP** (`--spec-type draft-mtp`): the MTP head proposes tokens,
  measured acceptance 0.52–0.73 (mean ~2.5–2.8 tokens per verified pass):
  +11–29%
- **Threads**: default = physical cores (8 here). 16 SMT threads:
  −50% in generation (measured). Ngram speculation variants
  (`ngram-cache`, `ngram-map-k4v`) measured worse than MTP on this
  machine (9.9–12.3 tok/s, acceptance 0.06–0.10): not used for qwen4.

Full sweep (each row a real measurement, 256 tokens, temp 0):
5.0 (shipping) · 5.7 (lm none) · 7.9 (ncmoe25, partial CPU experts)
· 11.6 (full GPU) · 14.6 (+q8 KV) · 15.2 (+FA) · **30.0 (+MoE cache 4096)**
· 29.2 (cache 2048) · 23.4 (cache with pageable mmap).

## 5. Final configuration (qwen4 preset defaults)

```
-m <shard1> --mmproj <mmproj> --no-mmproj-offload
-ngl 99 -cmoe -lm none --moe-cache-mib 2048
-c <ctx=131072> --parallel 1 -lv 4 --image-min-tokens 1024
-fa 1 -ctk q8_0 -ctv q8_0 --spec-type draft-mtp
--ple <ngram> --temp 0 --top-k 0 --top-p 1.0 --min-p 0.0
--alias qwen4-35b-a3b --host 127.0.0.1 --port 8080
```

Sampling defaults are greedy (`--temp 0 --top-k 0 --top-p 1.0 --min-p 0.0`)
for reproducible coding/agentic runs (E52: greedy and mild sampling both
9/10 on known-answers; the server's own 0.80/40/0.95/0.05 default also
9/10). Any flag after `--` on the `llama-manager start` command line
overrides them. `-ub` (default 512) is neutral: measured 128/256/512/1024
all within 27.9-29.9 tok/s noise at 131k (E52).

Flag by flag: `-ngl 99` all (dense) layers on GPU · `-cmoe` experts in
host RAM · `-lm none` experts pinned · `--moe-cache-mib 3072` VRAM cache
of hot experts (adjustable via `--moe-cache-mib`) ·
`-c/--ctx` context length · `-fa 1` flash attention ·
`-ctk/-ctv q8_0` quantized KV · `--spec-type draft-mtp` MTP speculation ·
`--ple` n-gram table as shard · `--no-mmproj-offload` vision projector
on CPU (saves VRAM). The Flint preset uses its own flag set
(`-ncmoe 49`, cpu-share 0, f16 KV, `--spec-type ngram-map-k` — see
`manager/server.go` and E43).

Minimum requirements: ~14 GB of free RAM for pinned experts (less with
`-- -lm mmap` passthrough). VRAM: ~6.5 GB must stay free
(dense+cache+KV+buffers); the desktop here uses ~1.7 GB.

## 6. The manager (llama-manager)

Installed only via Nix: `nix profile install .#manager` (the wrapper
sets `LLAMA_SERVER_BIN` to the flake's wrapped Vulkan build).

```bash
llama-manager models                    # list presets (present/missing)
llama-manager download                 # fetch default preset, verify SHA-256 (parallel across files)
llama-manager download --all           # fetch every preset
llama-manager start                    # ensure models, start, wait for /health
llama-manager start --preset ista-qwen4-iq2s
llama-manager start --host 0.0.0.0     # expose on the LAN (default 127.0.0.1)
llama-manager status                   # pid + /health + /v1/models
llama-manager stop                     # SIGTERM the recorded group, SIGKILL after 30s
llama-manager opencode-config          # print the OpenCode provider block (manual merge)
llama-manager opencode-install         # merge the block into opencode.json automatically (with .bak backup)
llama-manager start -- --api-key SEKRET  # extra args after -- go to llama-server
```

`opencode-install` resolves the config path as `--config` flag, else
`$XDG_CONFIG_HOME/opencode/opencode.json`, else
`~/.config/opencode/opencode.json`. It preserves every other key,
replaces only `providers.<key>`, writes atomically after a
`<path>.bak` copy of the previous file, and is idempotent. Missing
config file → created with the provider block. Invalid JSON → error,
file untouched.

Operational notes:

- Preset downloads land in `<models-dir>/<preset-id>/`. Models dir
  resolution: `--models-dir`, `$LLAMA_MANAGER_MODELS_DIR`,
  `/cache/models` when `/cache` exists (Medion boxes persist it), else
  `~/.local/share/llama-manager/models`. On this machine the ISTA
  preset's files are symlinks into `~/models/qwen4-35b-a3b-gsq-rco/`
  (IQ2_S shard + ngram + mmproj); the other presets are real files.
- State (pidfile + log): `~/.local/state/llama-manager/`
  (`llama-server.log` holds per-request measures: search `print_timing`).
- Stop never signals a foreign `llama-server`: pidfile + `/proc`
  cmdline verification before the signal. Real stop/restart cycle
  verified (E42).

## 7. State at 2026-12-16

- Tag `llama-manager-v0.1.0` on main; multi-model catalog with Flint
  as default preset (E43). Inkling 2 Mini tried and removed (17.5 tok/s,
  looped compute-bound without MTP — documented in MODELS.md as rejected).
- Server **running** via `llama-manager start` (Flint, :8080, healthy).
  Stop/start cycle verified on the real model (E42).
- Full evidence: `rdna2/EVIDENCE.md` E37–E44. Historical numbers from
  the original plan (pre-purchase RX 6600 projections): E30/E32/E33.
