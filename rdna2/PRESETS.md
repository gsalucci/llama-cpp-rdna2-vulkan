# Presets: models, quantization, context, cache, measured results

Reference sheet for every preset in the `llama-manager` catalog, plus the
presets removed so far. All speed numbers are measurements on the RX 6600
(8 GB, Vulkan, Ryzen 7 5700X, 32 GB RAM), greedy sampling. Details and per-run
evidence: `rdna2/EVIDENCE.md` (E41-E57); flags: `rdna2/GUIDE.md` section 5.

## Current catalog (2026-12-19)

| Preset ID | Model | Released | Quant | File size | Params B (total/active) | Context | KV | MoE cache | Gen tok/s | Prefill tok/s | Idle VRAM | Known answers | TB 2.1 (3) | Linux core (4) | Polyglot (6) | SWE-V (1) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `unsloth-flint-iq2xxs` | Flint-v1.1 40B-A2.5B | 2026-12-02 | IQ2_XXS | 11.9 GB | 39.8 / 2.5 | 262144 | q4_0 | 3072 MiB | 31.1 | 592 (4k) | ~7.5 GB | 9/10 | 1/3 | 1/4 | 0/6 | 0/1 |
| `ista-qwen4-iq2s` | Qwen4-35B-A3B | 2026-12-03 | IQ2_S | 13.4 GB | 35 / 3 | 262144 | q4_0 | 1664 MiB | 35.5 | 385 (3.1k) | 7520 MiB | 9/10 | 2/3 | 3/4 | 0/6 | 0/1 |
| `ukisai-qwen4-iq2xxs` | Swift-Qwen4-35B-A3B | 2026-12-07 | IQ2_XXS | 11.9 GB | 35 / 3 | 262144 | q4_0 | 1664 MiB | 33.9 | 387 (3.1k) | 7515 MiB | 9/10 | **3/3** | 2/4 | 0/6 | 0/1 |
| `tiel-coder-q3xl` | Tiel-Coder-35B-A3B | 2026-08-24 | Q3_K_XL | 16.1 GB | 35 / 3 | 229376 | q4_0 | 2048 MiB | 25.1 | 469 (4.2k) | 7446 MiB | 9/10 | 0/3 ⚠ | 0/4 ⚠ | 0/6 | 0/1 |
| `ling-3.0-tiny-q4km` (default) | Ling-3.0-tiny | 2026-08-10 | Q4_K_M | 4.82 GB | 7.9 / 1.3 | 131072 | q4_0 | full offload | **104–122** | 578 (89 tok) | 6655 MiB | **10/10** | 1/3 | **4/4** | 0/6 | 0/1 |
| `minicpm5-15b-a2.5b-q4km` | MiniCPM5-15B-A2.5B | 2026-11-18 | Q4_K_M | 9.12 GB | 15 / 2.5 | 262144 | q4_0 | 1664 MiB | 26.6 | 138 (86 tok) | 7220 MiB | **10/10** | 2/3 | 2/4 | 0/6 | 0/1 |
| `zaya1.5-8b-diffusion-q4km` | ZAYA1.5-8B-Diffusion | 2026-12-09 | Q4_K_M | 5.61 GB | 8.8 / 1.3 | 131072 | q4_0 | full offload | 74.0 | 369 (96 tok) | 7893 MiB | 9/10 | 1/3 | 3/4 | 0/6 | 0/1 |
| `lfm2.5-24b-a2b-qad-q4` | LFM2.5-24B-A2B | 2026-10-12 | QAD-Q4_0 | 13.58 GB | 24 / 2.45 | 131072 | q4_0 | 4096 MiB | 26.4 | 81 (87 tok) | 6652 MiB | 10/10 | 1/3 | 2/4 | 0/6 | 0/1 |

Notes:

- **Released**: first public release of the original model on Hugging Face
  (repo creation date), so we know when a preset is getting old. Tiel uses the
  release of its GGUF repo (base repo gated). Flint is Flint-v1.1
  (2026-12-02); the earlier Flint was 2026-10-21.
- **Params B (total/active)**: architecture parameter counts in billions.
  Quantization changes the bytes stored per weight, not the parameter count;
  the quantized file size is in the next column.
- **Quantization**: IQ2_S / IQ2_XXS for the Qwen4/Flint anchors (GSQ-RCO mixed
  per-tensor, owner decision: Q2-class maximum compression), Q3_K_XL for
  Tiel-Coder (MTP GGUF), Q4_K_M for Ling-3.0-tiny, MiniCPM5 and ZAYA, QAD-Q4_0
  for LFM2.5-24B-A2B (quantization-aware distillation checkpoint, trained to
  recover the accuracy lost to Q4_0).
- **Context**: native/trained maximum per model is larger for some presets
  (MiniCPM5 524288, Ling-3.0-tiny 131072 native with 262144 via YaRN);
  the preset value is what is served.
- **KV**: q4_0 halves KV VRAM/traffic vs q8_0. Flint/Qwen4/Tiel and the
  small presets use q4_0.
- **MoE cache**: VRAM cache of hot experts (`--moe-cache-mib`); experts stay
  pinned in RAM (`-lm none`). Ling-3.0-tiny is 4.82 GB and fits fully in VRAM,
  so no cache is used. MiniCPM5 at 262144 context uses 1664 MiB.
- **Prefill**: values from short prompts (86-90 tokens) understate long-prompt
  throughput; compare them only within the same prompt length.
- **Benchmark columns** (2026-12-19 overnight run, single attempt per task):
  - **TB 2.1 (3)**: official `terminal-bench/terminal-bench-2-1`, tasks
    `overfull-hbox`, `fix-git`, `git-multibranch`, agent `terminus-2`.
  - **Linux core (4)**: `terminal-bench-core` 0.1.1, tasks `hello-world`,
    `openssl-selfsigned-cert`, `heterogeneous-dates`, `fibonacci-server`,
    agent `terminus`.
  - **Polyglot (6)**: official `aider/aider-polyglot`, 8 requested, 6
    completed (2 trials missing the reward file), agent `aider`. The aider
    edit format is a known weak spot: this measures "works with aider" more
    than raw coding.
  - **SWE-V (1)**: official `swe-bench/swe-bench-verified`, one task
    (`matplotlib__matplotlib-14623`), agent `swe-agent`.
  - ⚠ Tiel: the llama-server connection died on every task in both TB runs
    (`litellm.InternalServerError` / `unknown_agent_error`). Treat Tiel at
    229376 context as not safely usable for agentic workloads until
    reconfigured.
  - These are tiny samples: one task of difference is noise. Not comparable
    to official leaderboard numbers.
- **Idle VRAM** includes the desktop baseline (~0.6-1 GB).

## Optimization sweep (E57)

Tested per preset: KV type, MoE cache size, ubatch, context extension (YaRN),
speculation. Adopted changes: MiniCPM5 context 131072 -> 262144 (65k needle
3/3, 26.6 tok/s). Rejected:

- Ring YaRN 4x to 131072: 65-70 tok/s but 0/3 needle at 32k (1024-token
  budget) and 0/3 at 65k (2048-token budget). Ring stays 32768.
- Ring q4_0 KV + ub1024: 74.3 tok/s vs 72.9 base, but known-answers 7/10 vs
  8/10. Ring stays q8_0/c4096/ub2048.
- Ring and Ling-3.0-tiny `--spec-type draft-mtp`: server refused to start
  (no usable MTP head in these GGUFs/build).
- Ling-3.0-tiny YaRN 2x to 262144: 104 tok/s but 65k prefill crashed the
  Vulkan device (`vk::DeviceLostError`). Stays 131072/ub512.
- MiniCPM5 faster alternative at 131072: cache 3072 + ngram = 40.3 tok/s
  (vs 26.6 at 262144). Speed option, not the default.
- Ring was removed after this sweep (E58): Ling-3.0-tiny dominates it.

Generation values vary ~10-20% between runs (GPU clocks, desktop load);
only same-run deltas are compared. The main presets table shows ranges
where a preset was re-measured in this sweep.

## Quantization comparison (same model, different rung)

- Ring-mini-2.0 Q2_K (official, 6.07 GB) vs Q4_K_M (official, 9.91 GB), same
  flags: Q2 generated 28334 tokens in one episode without stopping (450 s,
  then the 32768 context truncated it) and scored 0/4 on the subset; Q4
  scored 1/4 with bounded outputs. **Q2_K rejected for reasoning models.**
- Third-party ladders (bartowski, bloomer010) offer extra rungs with imatrix:
  Ring IQ2_S 4.70 GB, Ling-3.0-tiny IQ2_M 2.70 GB, MiniCPM5 IQ3_XS 7.00 GB /
  IQ2_S 5.29 GB. No published per-model quality deltas exist; local A/B is
  required. Official repos were chosen for the adopted presets.

## Removed presets

| Preset | Model | Quant | Removed | Reason |
|---|---|---|---|---|
| `ring-mini-2.0-q4km` | Ring-mini-2.0 | Q4_K_M | 2026-12-19 (E58) | Dominated by Ling-3.0-tiny (context, speed, known-answers, TB subset) |
| `ling-mini-q4km` | Ling-mini-2.0 | Q4_K_M | 2026-12-19 (E56) | Replaced by Ring-mini-2.0, Ling-3.0-tiny, MiniCPM5-15B-A2.5B (owner decision) |
| `trinity-mini-q4km` | Trinity-Mini | Q4_K_M | 2026-12-19 (E55) | Heavy reasoner, weak long-context retrieval (0/3 at 32k), 21.6 tok/s |
| inkling-2-mini | Inkling 2 Mini | GSQ-RCO IQ3_XXS | 2026-12-16 (E43) | ~17.5 tok/s plateau, looped compute-bound without MTP |

## Keeping release dates current

The **Released** column is the first public release of the original model on
Hugging Face (repo creation date). Update it when you revisit the presets:

1. Query the model repo (or the GGUF repo when the base repo is gated):
   `curl -s https://huggingface.co/api/models/<org>/<repo> | grep -o '"createdAt":"[^"]*"'`
   Use `lastModified` to spot later revisions, but keep `createdAt` in the table:
   it is the release date.
2. To check whether the family has something newer, list the author's models
   newest first:
   `curl -s 'https://huggingface.co/api/models?author=<org>&sort=createdAt&direction=-1&limit=20'`
   (for LiquidAI, inclusionAI, openbmb, unsloth, ukisai, peculiar-ragdoll...).
3. Consider a swap when the preset is older than the newest generation of its
   family (e.g. Ling 2.0 -> 3.x) or older than ~6 months. A newer model is a
   candidate, not an automatic replacement: re-measure before adopting.
4. Re-measure with the same harness used in E53-E57: 512-token coding
   generation, 10 known-answer prompts, multi-needle at the target context,
   and the terminal-bench 4-task subset when possible. Record the result in
   `rdna2/EVIDENCE.md` and update this table only for adopted presets.
5. After adopting, delete the old model dir and preset (and note it in the
   removed table), so disk and catalog stay clean.

Last verified: 2026-12-19.

## Linux matrix (partial)

Runs on 2026-12-20/21/22: the first two were stopped on owner request
to rest the GPU, the last completed LFM's TB Linux. One attempt per task.
TB 2.1 Linux sample = 14 tasks; v1 core = 8 tasks.

| Preset | TB 2.1 Linux (14) | v1 core (8) |
|---|---|---|
| `unsloth-flint-iq2xxs` | 2/14 (14%) | 1/8 (13%) |
| `ukisai-qwen4-iq2xxs` | **5/14 (36%)** | **4/8 (50%)** |
| `ling-3.0-tiny-q4km` | 0/14 | 1/8 |
| `zaya1.5-8b-diffusion-q4km` | 1/14 | 1/8 |
| `lfm2.5-24b-a2b-qad-q4` | 1/14 | 1/8 |

Most failures are agent timeouts or parse errors, not wrong answers: the
tasks are long for 25-122 tok/s models. Several suite runs hit the 1.5 h
wall-clock cap. Single attempt and small samples: differences of one or two
tasks are noise. Details: `tests/tests-execution/RESULTS.md` (E61).

## Hardware envelope

RX 6600: 8573 MiB VRAM total, ~224 GB/s. Keep server idle VRAM under
~7.7 GB and leave ~0.8-1 GB for prefill buffers. Models whose 4-bit file is
under ~7 GB can live fully in VRAM; larger ones use the MoE expert cache
path (experts pinned in host RAM, hot experts cached in VRAM).
