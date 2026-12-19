# Guide: local models on RX 6600 — presets, memory, speed, manager

Operational document written 2026-12-13 following the owner's "at least
20 tok/s, usable" directive (see AGENTS.md), updated 2026-12-19 for the
five tuned presets. All speed numbers below are **measurements on this
machine** (RX 6600 8 GB, Ryzen 7 5700X, 32 GB RAM), not projections.
The original plan's historical numbers (RX 6600 never measured back then)
remain in `rdna2/EVIDENCE.md` (E30/E32/E37–E44).

## TL;DR

| | before (shipping flags) | now (manager defaults) |
|---|---|---|
| Generation | 5.0 tok/s | **25.1–121.8 tok/s** by preset (default Ling-3.0-tiny ~122) |
| Prefill | ~6–190 tok/s depending on case | **81–1892 tok/s** at 3–4k; ~280–300 tok/s at 64k |
| Context | 131072 (f16) | up to **262144** (Flint, ISTA, Swift, MiniCPM5); 229376 Tiel; 131072 Ling-3.0-tiny, ZAYA, LFM |
| Server | — | `llama-manager start` → `http://127.0.0.1:8080/v1` |

> **Update 2026-12-19 (E53/E54/E56):** the manager serves eight tuned presets:
> `ling-3.0-tiny-q4km` (default, 131072 context, ~122 tok/s),
> `unsloth-flint-iq2xxs` (262144 context, ~31 tok/s),
> `ista-qwen4-iq2s` and `ukisai-qwen4-iq2xxs` (262144, ~34–35 tok/s),
> `tiel-coder-q3xl` (229376, ~25 tok/s),
> `minicpm5-15b-a2.5b-q4km`
> (262144, ~27 tok/s), `zaya1.5-8b-diffusion-q4km` (131072, ~74 tok/s),
> `lfm2.5-24b-a2b-qad-q4` (131072, ~26 tok/s). Inkling 2 Mini (17.5 tok/s, looped compute-bound
> without MTP), Trinity-Mini (weak long-context retrieval and heavy
> reasoning, E54) and Ling-mini-2.0 (replaced, E56) were removed; do not
> retry them, see `rdna2/MODELS.md`. Sections 1–4 describe Qwen4
> mechanics; section 5 lists the exact per-preset flags and measured
> results.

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

## 2. Context: how much each preset has

Final manager defaults (measured, E53/E54/E56):

| Preset | Context | KV | MoE cache | Generation | Known answers |
|---|---|---|---|---|---|
| Flint IQ2_XXS | 262144 | q4_0 | 3072 | 31.1 tok/s | 9/10 |
| ISTA Qwen4 IQ2_S | 262144 | q4_0 | 1664 | 35.5 tok/s | 9/10 |
| Swift Qwen4 IQ2_XXS | 262144 | q4_0 | 1664 | 33.9 tok/s | 9/10 |
| Tiel-Coder Q3_K_XL | 229376 | q4_0 | 2048 | 25.1 tok/s | 9/10 |
| Ling-3.0-tiny Q4_K_M | 131072 | q4_0 | full offload | 121.8 tok/s | 10/10 |
| MiniCPM5-15B-A2.5B Q4_K_M | 262144 | q4_0 | 1664 | 26.6 tok/s | 10/10 |
| ZAYA1.5-8B-Diffusion Q4_K_M | 131072 | q4_0 | full offload | 74.0 tok/s | 9/10 |
| LFM2.5-24B-A2B QAD-Q4_0 | 131072 | q4_0 | 4096 | 26.4 tok/s | 10/10 |

- KV q4_0 halves KV traffic/VRAM vs q8_0 and enables 262144 context
  (Qwen4 KV at 262144 is ~2.9 GB; 65536 needs ~0.7 GB).
- Qwen4 presets must use `-ub 768`: `-ub 1024` lost the Vulkan device
  at 64k prefill, `-ub 2048` already at 32k (E54).
- Ling-3.0-tiny uses `-ub 512`: `-ub 2048` lost the Vulkan device on a
  32k prefill (E56).
- Ling-3.0-tiny is trained at 131072 (256K via YaRN), MiniCPM5 at 524288.
- Override with `llama-manager start --ctx <n> --moe-cache-mib <m>`.

## 3. Memory map: SSD, RAM, VRAM

| Where | What | How much | Notes |
|---|---|---|---|
| **SSD** | GGUF files per preset | ~10–48 GB on disk | the warehouse; read once at startup |
| **Host RAM** | pinned experts (`-lm none`) | ~10–14 GB depending on preset | copied from SSD at startup, pages locked (`mlock`) |
| **RAM (page cache)** | n-gram table (Qwen4 `--ple`) | ~0.5 GB resident | fault-in on demand from SSD |
| **VRAM (server)** | dense weights + expert cache 1664–3072 MiB + KV + buffers | ~5.4–7.7 GB measured | plus desktop ~0.6–1.1 GB |
| **VRAM (rest)** | — | — | cold experts stay in host RAM |

Direct answers to the usual questions:

- **SSD offload?** At rest, yes: all weights live as files on SSD. At
  startup the experts are read from SSD **once** and pinned in RAM; from
  then on cache misses rise from RAM, not from disk. The n-gram table
  (21.7 GB) instead stays mmap'd on SSD and pages only what is needed
  (~0.5 GB resident measured).
- **RAM beyond VRAM?** Yes, it is the heart of the configuration:
  ~10–14 GB of pinned experts in host RAM. Without enough RAM, fall back to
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
   1664–3072 MiB VRAM cache covers most hot accesses (per preset, E54).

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

- **quantized KV**: q8_0 (and q4_0 at long context) halves KV traffic
  and VRAM vs f16, freeing VRAM for the expert cache/context (+25%
  measured for q8: 11.6 → 14.6 tok/s alone, E43; q4_0 enables 262k
  context, E53/E54)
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

## 5. Final configuration (manager preset defaults, E54)

All presets use greedy sampling (E52): `--temp 0 --top-k 0 --top-p 1.0
--min-p 0.0`. Any flag after `--` on the `llama-manager start` command
line overrides them.

**Flint** (`unsloth-flint-iq2xxs`) — context 262144, q4_0 KV, cache 3072:
```
-m <flint> -ngl 99 -ncmoe 49 -lm none --moe-cache-mib 3072 --moe-cache-cpu-share 0
-c 262144 --parallel 1 -lv 4 -b 4096 -ub 2048 -fa 1 -ctk q4_0 -ctv q4_0
--spec-type ngram-map-k --fit off --alias flint-40b --host 127.0.0.1 --port 8080
```
Measured 31.1 tok/s, prefill 592 tok/s at 4k, VRAM 7.4–7.5 GB, 32k and
64k needle 3/3, known-answers 9/10 (E53).

**Qwen4 ISTA / Swift** (`ista-qwen4-iq2s`, `ukisai-qwen4-iq2xxs`; arch
`qwen4exp`) — context 262144, q4_0 KV, cache 1664, batch 4096/ubatch 768:
```
-m <shard1> [--ple <ngram>] --mmproj <mmproj> --no-mmproj-offload
-ngl 99 -cmoe -lm none --moe-cache-mib 1664 -c 262144 --parallel 1 -lv 4
--image-min-tokens 1024 -b 4096 -ub 768 -fa 1 -ctk q4_0 -ctv q4_0
--spec-type draft-mtp --alias qwen4-35b-a3b --host 127.0.0.1 --port 8080
```
Measured: ISTA 35.5 tok/s, prefill 385 at 3.1k (290 at 64k), VRAM
7.5 GB, 64k needle 3/3, known-answers 9/10; Swift 33.9 tok/s, prefill
387, VRAM 7.5 GB, 64k needle 3/3, known-answers 10/10. `-ub 1024`
failed long prefill at 64k with `DeviceLostError`; `-ub 768` is
required for stable 64k prefill (E54).

**Tiel-Coder** (`tiel-coder-q3xl`; arch `qwen35moe`) — context 229376,
q4_0 KV, cache 2048, batch 4096/ubatch 1024:
```
-m <tiel> -ngl 99 -cmoe -lm none --moe-cache-mib 2048 -c 229376
--parallel 1 -lv 4 -b 4096 -ub 1024 -fa 1 -ctk q4_0 -ctv q4_0
--spec-type draft-mtp --fit off --alias tiel-coder-35b --host 127.0.0.1 --port 8080
```
No mmproj/PLE. Measured 25.1 tok/s, prefill 469 at 4.2k (300 at 64k),
VRAM 7.5–7.7 GB, 32k and 64k needle 3/3, known-answers 9/10. Cache 2560
at 196k broke known-answers (0/10); 245760 needs cache ≤1408 and drops
to ~20.4 tok/s (E54).

**Ling-3.0-tiny** (`ling-3.0-tiny-q4km`; arch `bailing3`, hybrid KDA+MLA,
MTP layers present but speculation off) — context 131072, q4_0 KV, full
offload (no MoE cache), batch 4096/ubatch 512:
```
-m <ling3> -ngl 99 -lm none -c 131072 --parallel 1 -lv 4 -b 4096 -ub 512
-fa 1 -ctk q4_0 -ctv q4_0 --spec-type none --alias ling-3.0-tiny
--host 127.0.0.1 --port 8080
```
Measured 121.8 tok/s, prefill 578, VRAM 6.7 GB, known-answers 10/10.
`-ub 2048` lost the Vulkan device on a 32k prefill (E56). Q4_K_M 4.82 GB
fits fully in VRAM, so no expert cache is used.

**MiniCPM5-15B-A2.5B** (`minicpm5-15b-a2.5b-q4km`; arch `minicpm5`, no
MTP) — context 262144 of 524288 trained, q4_0 KV, cache 1664, batch
4096/ubatch 2048:
```
-m <minicpm5> -ngl 99 -cmoe -lm none --moe-cache-mib 1664 -c 262144
--parallel 1 -lv 4 -b 4096 -ub 2048 -fa 1 -ctk q4_0 -ctv q4_0
--spec-type none --alias minicpm5-15b-a2.5b --host 127.0.0.1 --port 8080
```
Measured 26.6 tok/s, prefill 138, VRAM 7.2 GB, known-answers 10/10,
65k needle 3/3. Best terminal-bench subset of the small presets (3/4 at
131072, E56). Speed alternative at 131072 with cache 3072 + ngram:
40.3 tok/s (E57).

**ZAYA1.5-8B-Diffusion** (`zaya1.5-8b-diffusion-q4km`; arch `zaya`, no MTP
in this GGUF) — context 131072, q4_0 KV, full offload, batch 4096/ubatch
1024:
```
-m <zaya> -ngl 99 -lm none -c 131072 --parallel 1 -lv 4 -b 4096 -ub 1024
-fa 1 -ctk q4_0 -ctv q4_0 --spec-type none --alias zaya1.5-8b-diffusion
--host 127.0.0.1 --port 8080
```
Measured 74.0 tok/s, prefill 369, VRAM 7.9 GB (tight), known-answers
9/10, 32k needle 3/3 (64k inconclusive at 256-token budget). 8.8B total /
1.3B active, self-speculative diffusion draft heads are not used by the
autoregressive llama.cpp path.

**LFM2.5-24B-A2B** (`lfm2.5-24b-a2b-qad-q4`; arch `lfm2moe`, no MTP) —
context 131072, q4_0 KV, cache 4096, batch 4096/ubatch 1024:
```
-m <lfm> -ngl 99 -cmoe -lm none --moe-cache-mib 4096 -c 131072
--parallel 1 -lv 4 -b 4096 -ub 1024 -fa 1 -ctk q4_0 -ctv q4_0
--spec-type none --alias lfm2.5-24b-a2b --host 127.0.0.1 --port 8080
```
Measured 26.4 tok/s, prefill 81, VRAM 6.65 GB, known-answers 10/10,
32k needle 3/3 (1024-token budget). QAD-Q4_0 = quantization-aware
distillation checkpoint. Cache sweep: 1664 18.4 tok/s, 2560 21.2,
3072 23.0, 4096 26.4.

Flag reference: `-ngl 99` dense layers on GPU · `-cmoe` experts in host
RAM · `-lm none` experts pinned · `--moe-cache-mib` VRAM cache of hot
experts · `-c/--ctx` context length · `-fa 1` flash attention ·
`-ctk/-ctv q4_0|q8_0` quantized KV · `--spec-type draft-mtp` MTP
speculation (absent on the Ling-3.0-tiny, MiniCPM5, ZAYA and LFM presets) ·
`--ple` n-gram table shard · `--no-mmproj-offload` vision projector on CPU
(saves VRAM).

Minimum requirements: ~14 GB of free RAM for pinned experts (less with
`-- -lm mmap` passthrough). VRAM: 8 GB card; measured presets use
~5.4–7.7 GB total including desktop, and long prefill needs roughly 1 GB
free VRAM (E54).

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
file untouched. Presets: `ling-3.0-tiny-q4km` (default),
`unsloth-flint-iq2xxs`, `ista-qwen4-iq2s`, `ukisai-qwen4-iq2xxs`,
`tiel-coder-q3xl`, `minicpm5-15b-a2.5b-q4km`,
`zaya1.5-8b-diffusion-q4km`, `lfm2.5-24b-a2b-qad-q4`.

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

## 7. State at 2026-12-19

- Eight tuned presets in the manager catalog: Ling-3.0-tiny (default), Flint,
  Qwen4 ISTA, Qwen4 Swift, Tiel-Coder, MiniCPM5-15B-A2.5B,
  ZAYA1.5-8B-Diffusion, LFM2.5-24B-A2B; per-preset flags and measurements
  in section 5 and E53/E54/E56/E57/E60. Inkling 2 Mini (E43), Trinity-Mini
  (E55), Ling-mini-2.0 (E56, replaced) and Ring-mini-2.0 (E58, dominated)
  were removed; do not retry them (`MODELS.md`).
- All presets measured on the RX 6600. 64k needle validation passed on
  Flint, ISTA, Swift, Tiel, MiniCPM5. Real terminal-bench subset (E56):
  MiniCPM5 3/4, Ling-3.0-tiny 2/4 (Ring, removed, was 1/4 Q4 and 0/4 Q2).
- Server runs via `llama-manager start` on :8080. Stop/start cycle
  verified on the real model (E42).
- Full evidence: `rdna2/EVIDENCE.md` E37–E59. Historical numbers from
  the original plan (pre-purchase RX 6600 projections): E30/E32/E33.
