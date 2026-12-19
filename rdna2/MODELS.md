# Candidate models for RX 6600 8GB + 32GB RAM — scores and comparison

Collection from 2026-12-13/16 (published benchmarks and HF metadata only;
no downloads made for this survey). Fixed references chosen by the owner:
**Flint 40B-A2.5B** and **Qwen4-35B-A3B**. Everything else is put in
relation to these two.

Methodology warning: Terminal-Bench versions (2.0 / 2.1 / 4.1) and
harnesses (scaffold, temperature, budget) change scores by 30–50%.
Comparisons only make sense within the same version/source. Speed
estimates for this machine are projections (bandwidth ratio 224/360 GB/s
towards published measurements on other GPUs), not measurements.

Setup constraints (measured, E41): ~6.4 GB usable free VRAM,
~20–24 GB comfortably pinnable RAM for experts (32 GB total minus
OS/desktop), llama.cpp MoE cache (`src/llama-moe-cache.cpp`) already in
the pinned build. Goal: ≥20 tok/s generation + fast prefill, agentic
quality (tool-calling, terminal task completion) prioritized over raw speed.

## Choice (owner, 2026-12-13)

The final candidates are two: **Qwen4-35B-A3B** and **Flint 40B-A2.5B**
(Inkling 2 Mini tried and discarded on 2026-12-16, measured at 17.5 tok/s
at home: dedicated section below and EVIDENCE E43). All other models in
this document remain documented for comparison but are out of the shortlist.
Next step evaluated: expert pruning targeted at coding/agentic use
(dedicated section below).

## Anchor models

### Flint 40B-A2.5B (Recursive, Oct 2026)

- 39.8B total / 2.5B active, 49 layers (47 MoE, expert 2048×512×3),
  35 sliding-window layers + 14 full-attention
- Vendor-declared scores: SWE-bench Pro v2 **89.7%**,
  SWE-bench Verified **74.2%**, Terminal-Bench 2.1 **54.9%**,
  LiveCodeBench v6 80.3%
- GGUF (Unsloth UD): IQ1_M 11.4 GB · Q3_K_XL 18.5 GB · **Q4_K_M 23.4 GB**
  (ggml-org) · Q4_K_XL 25.1 GB · Q5_K_XL 29.9 GB
- Publicly validated recipe (RTX 3060 12GB): ~20 GB experts pinned in RAM,
  MoE cache 2944 MiB, ctx 131072 f16 KV, `-b/-ub 4096`:
  **58.8 tok/s decode, 1708 tok/s prefill**, needles 3/3 at 120k
- Support in our build: yes (`src/models/flint.cpp`, b13083)
- Estimated on RX 6600: ~28–36 tok/s (projection from bandwidth);
  RAM fits, VRAM tight with cache 2048–2944 MiB at ctx 65536
- **Measured at home (E43): ~35 tok/s short, 33.8 tok/s long-gen,
  340 tok/s long prefill** with cpu-share 0 (the recipe's 0.95 measured
  2× slower here), cache 4096 MiB, default ubatch

### Qwen4-35B-A3B (current)

- 35B total / ~3B active, 41 blocks (40 + MTP), hybrid Gated DeltaNet +
  sparse attention, separate 21.7 GB n-gram table
- Scores: Terminal-Bench 2.0 **48.9%** (independent paired test,
  omidsaffari); TB 4.1: **21.2%** (Artificial Analysis, much harder
  version); DeepSWE v1.1 **61.8**, NL2Repo **51.7** (Qwen chart via omidsaffari)
- Local agentic proof (holon.run, UD-Q4_K_XL): 22/24 multi-turn repo
  tasks, ~5 turns/task, 3.27× faster than the dense reference
- GGUF: IQ3_XXS 15.5 GB (ISTA, **measured here: 30 tok/s gen, 295 tok/s
  prefill**) · IQ2_S 13.4 GB (34.1 tok/s measured 512-token,
  32.8 long-gen) · Q4_K_M ~32.9 GB total
  (measured by third parties on 3060 Ti 8GB: ~52 tok/s decode;
  here expected ~25, projection) · UD-Q4_K_XL 36.2 GB (used by holon.run
  on 24GB/64GB, out of RAM reach here)

## Other candidates, in relation to the anchors

### Inkling 2 Mini (Thinking Machines) — TRIED AND DISCARDED (2026-12-16)

- 26.4B total / 3.4B active (~5.4B effective with looping), looped-MoE
  architecture, support present in our build (LLM_ARCH_INKLING2/LOOP)
- Published scores: Terminal-Bench 2.1 **71.6%** (pi harness; Qwen3.8-27B:
  73.0 in the same table), DeepSWE v1.1 **48.2%** (vs Qwen3.8-27B 42.2)
  → TB 2.1 well above Flint (54.9) and Qwen4 (70.11 in the ukisai-Swift
  table, different harness: indicative comparison only)
- GGUF: ISTA GSQ-RCO IQ3_XXS **10.6 GB**, IQ3_S 11.4 GB; Unsloth UD-Q4_K_M 16.6 GB
- **Measured at home (E43): plateau ~17.5 tok/s** in every configuration
  (full-offload 13.9, cache+lmnone 17.0, ub32/cache4096 17.5, ngram 17.4;
  long-gen 17.8; long prefill 37 tok/s). No MTP layers
  (`--spec-type draft-mtp` fails to load). The looped graph reserves
  4.5 GB of compute buffer at ubatch 512 and stays compute/dispatch-bound:
  the bottleneck is structural (looping), not tuning.
- Verdict: removed from catalog, code and disk on 2026-12-16.
  **Do not retry on this GPU** until hardware or engine changes.

### GLM-4.7-Flash (Z.ai, Jan 2026)

- 30B total / ~3B active (3.6B according to Unsloth), 200k context
- Scores: SWE-bench Verified **59.2%** (benchlm, paired comparison:
  Qwen3-Coder-30B 51.6 on the same benchmark); no published TB found
- GGUF: UD-IQ3_XXS 12.9 GB · **Q4_K_M 18.3 GB** · UD-Q4_K_XL 17.5 GB
- Fit: comfortable everywhere (pinned experts ~16 GB); expected speed in
  the Qwen4 class at equal quantization (projection). Strong user reports
  for agentic coding, but no published TB to anchor it against Flint/Qwen4

### Qwen3.6-35B-A3B (Qwen4's predecessor)

- Same 35B/3B chassis, no built-in n-gram table like Qwen4 GSQ
- Scores (Qwen harness): SWE-bench Verified **73.4%**, TB 2.0 **51.5%**
  → TB 2.0 above Qwen4 (48.9% in the independent test; different harnesses,
  indicative). NL2Repo 29.4 (different harness from Qwen4's 51.7: not comparable)
- GGUF: Q4_K_M ~20.4 GB → pinned experts ~18 GB, good fit; expected speed
  in the Qwen4 class (projection)

### Qwen3-Coder-Next (80B-A3B, Feb 2026)

- 80B total / 3B active, hybrid (base Qwen3-Next-80B)
- Scores: SWE-bench Verified **70.6%**, TB 2.0 **51.7%** (local unsloth table)
  → high agentic quality, in line with Flint/Qwen4
- GGUF: IQ3_XXS 28.5 GB · Q4_K_M 48.5 GB
- Fit: **rejected for RAM** — experts are ~75B parameters: pinning them
  needs ~26–30 GB already at IQ3, beyond the comfortable budget in
  32 GB total; in mmap+streaming the speed would drop under 20 tok/s (estimate)

### GLM-5.3-Flash (Z.ai) — rejected for size

- **320B total / 18B active**, multimodal. Excellent scores (TB 2.1 **84.3%**,
  DeepSWE 63.4) but a datacenter/128GB+ hardware class
- GGUF: smallest UD-IQ1_S **93.1 GB**; even at ~1 bit it would be ~40 GB
  of experts alone, beyond pinnable RAM; active traffic ~5–6 GB/token
  → a few tok/s realistically (estimate). Not quantizable into usable
  range on this hardware (see the dedicated analysis in GLM53-CUSTOM.md)

### Ling-mini-2.0 / Ring-mini-2.0 (InclusionAI)

- 16.3B total / 1.43B active (1/32), **32,768 native context** (128K via
  YaRN). Ling-mini-2.0 was adopted in E54 and **removed 2026-12-19**
  (E56, owner decision: replaced by newer models).
- Ring-mini-2.0 is the reasoning-tuned sibling (Long-CoT SFT + RLVR +
  RLHF), same base and context. Measured RX 6600 (E56): Q4_K_M preset
  `ring-mini-2.0-q4km`, ctx 32768, q8_0 KV, cache 4096, `-b 4096 -ub 2048`:
  **77.8 tok/s**, prefill 157 (90-token prompt), VRAM 7.0 GB,
  known-answers 8/10, terminal-bench subset 1/4. Adopted, then **removed
  2026-12-19** (E58): dominated by Ling-3.0-tiny (context 32k vs 131k,
  speed 78 vs 122 tok/s, known 8/10 vs 10/10, terminal-bench 1/4 vs 2/4).
- Its official Q2_K (6.07 GB) collapses on reasoning: 28,334-token
  runaway generation, terminal-bench 0/4. Do not use Q2.

### ZAYA1.5-8B-Diffusion (Zyphra)

- **8.8B total / 1.3B active** MoE (16 experts, top-1), hybrid attention,
  **131072 context**, Apache-2.0. Self-speculative diffusion draft heads
  (0.67B) are not used by llama.cpp's autoregressive path.
- Measured RX 6600 (E60): Q4_K_M 5.61 GB preset `zaya1.5-8b-diffusion-q4km`,
  ctx 131072, q4_0 KV, full offload, `-ub 1024`: **74.0 tok/s**, prefill
  369, VRAM 7.9 GB (tight), known-answers 9/10, 32k needle 3/3,
  terminal-bench 2.1 subset 1/3. Adopted.

### LFM2.5-24B-A2B (Liquid AI)

- **24B total / 2.45B active** MoE, **131072 context**, LFM Open License.
  QAD-Q4_0 is the quantization-aware distillation checkpoint, trained to
  recover the accuracy lost to Q4_0.
- Measured RX 6600 (E60): QAD-Q4_0 13.58 GB preset `lfm2.5-24b-a2b-qad-q4`,
  ctx 131072, q4_0 KV, cache 4096, `-ub 1024`: **26.4 tok/s** (cache 1664:
  18.4), prefill 81, VRAM 6.65 GB, known-answers 10/10, 32k needle 3/3
  (1024-token budget), terminal-bench 2.1 subset 1/3. Adopted.

### Ling-3.0-tiny (InclusionAI)

- Ling 3.0 generation: **7.9B total / 1.3B active** MoE, 128 experts
  top-8 + shared, hybrid KDA+MLA attention, **131,072 native context**
  (262,144 via YaRN), built-in MTP/NEXTN layers, MIT.
- Measured RX 6600 (E56): Q4_K_M preset `ling-3.0-tiny-q4km`, ctx 131072,
  q4_0 KV, full offload (4.82 GB fits VRAM), `-ub 512`:
  **121.8 tok/s**, prefill 578, VRAM 6.7 GB, known-answers 10/10,
  terminal-bench subset 2/4. `-ub 2048` lost the Vulkan device on a 32k
  prefill. Adopted.

### MiniCPM5-15B-A2.5B (OpenBMB)

- **15B total / 2.5B active** MoE (160 experts, 16+1 shared), 28 layers,
  **524,288 trained context**, hybrid thinking, agentic RL + on-policy
  distillation, Apache-2.0.
- Measured RX 6600 (E56): Q4_K_M preset `minicpm5-15b-a2.5b-q4km`,
  ctx 131072, q4_0 KV, cache 1664, `-b 4096 -ub 2048`: **22.2 tok/s**,
  prefill 119, VRAM 5.5 GB, known-answers 10/10, terminal-bench subset
  **3/4** (best of the small presets). Adopted.

### ERNIE-4.5-21B-A3B (Baidu)

- 21B total / 3B active; Q4_K_M GGUF 14.2 GB — fits comfortably
- Negative signals for agentic use: SWE-Arena dataset marks
  `tool_calling: false`; one third-party eval reports tool-calling 0/40.
  No published TB found. Rejected until contrary evidence emerges

### Nemotron-3-Nano-30B-A3B (NVIDIA)

- 30B/3B, abundant GGUFs; high published peak speed
  (llamaperf: 93 tok/s gen on unspecified GPU in Q4_K_M)
- Weak scores where it counts: TB hard subset **8.5**, LiveCodeBench **12.1%**.
  Rejected for coding/agentic use

### gpt-oss-20b (OpenAI)

- 21B/3.6B active, MXFP4 ~12 GB — easy fit
- SWE-bench Verified 60.7% (reported by OpenAI) but **Terminal-Bench 2.0: 3.4%**
  (mini-SWE-agent): weak exactly on autonomous terminal work. Rejected for this use

### Qwen3.8-27B (dense) and Qwen3-Coder-30B-A3B — rejected by profile

- Qwen3.8-27B: TB 2.1 **73.0%** (highest in the list) but dense:
  27B active = ~16.5 GB read per token in Q4 → a few tok/s here
  (in the holon tests: 5–10 min/task on 64 GB Apple Silicon)
- Qwen3-Coder-30B-A3B: TB 31.3% (old version), SWE 51.6%;
  in the holon trial: fast but wandering (23–37 turns, timeouts on nearly
  half the suite)

## Expert pruning: removing the experts you don't need

Idea: keep only the experts most used on a coding/agentic calibration
corpus, delete the rest, reducing file size, pinned RAM, and cache misses.
Already done by others, at three levels of availability:

### Who already did it (downloadable from HF)

- **ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-Coder**: ISTA's official
  expert-pruned release (512→256 experts/layer, chosen with RCO on
  code + agentic + vision calibration data; claims 91.3% of the full
  model's SWE-bench Verified). Proves the method at scale. Different
  (larger) model, outside our shortlist.
- **xero0000/Qwen3.6-35B-A3B-128E-Pruned-GGUF**: 256→128 experts/layer,
  top-k 8 unchanged (Qwen3.6 is Qwen4's direct predecessor, same chassis).
- **ManniX-ITA/Qwen3.6-27B-A3B-Coder-MTP-GGUF**: 256→184 experts,
  code-targeted selection, ~35B→27B declared.
- **patrickbdevaney/GLM-5.3-Flash-REAP50-GGUF**: 288→144 experts/layer
  (size/quality anyway out of RAM reach for us, see above).

### Existing tooling

- **Upstream llama.cpp**: `tools/moe-pruning/gguf_prune.py` (REAP score:
  frequency × activation magnitude per expert; slices `ffn_*_exps`
  tensors and the router, patches metadata). **Absent from our pinned
  b13083 tree** (verified: no `tools/moe-pruning/`).
- **moe-scalpel** (lucafulgenzi/moe-scalpel): domain-aware profiling +
  surgical pruning on GGUF (independent per-layer keep-lists).
- ggml-org discussion #25622: per-expert imatrix stats used to prune
  25% of OLMoE experts — proof of the method on a domain corpus.

### Availability for our models (verified 2026-12-13 via HF API)

- **Qwen4-35B-A3B**: no serious pruned GGUF found (only amateur
  "Pruned-Abliterated" variants, different purpose: removing filters,
  not optimizing speed/coding quality)
- **Flint 40B-A2.5B**: no pruned variant found

### Feasibility in-house (if decided)

1. **Profile**: count expert selections per layer on a coding/agentic
   corpus (this repo + harness known-answers + exercise code) with a
   counting patch in `build_moe_ffn` (C++ in the fork, JSON dump at exit)
   — our tree's imatrix has no per-expert stats, the patch is needed.
2. **Slicing**: remove expert rows from `ffn_gate/up/down_exps`
   (shared expert untouched), remap router rows `ffn_gate_inp`,
   update `expert_count` metadata. On quantized tensors blocks are
   per-row: row slicing is safe. Tool choice to decide: the upstream
   tool is Python (`gguf-py`), banned by our rules for code we write —
   a Go cutter (same language as the manager) or C++ in the fork is
   the coherent path.
3. **Expected result** (projection, to be measured): halving experts
   (256→128) drops pinned experts from ~13.7 to ~7 GB (Qwen4 IQ3),
   file from 15.5 to ~8.5 GB, and raises the VRAM-cache coverage
   fraction: expect +20–40% tok/s. Risk: quality outside the calibration
   domain (general chat, other languages) degrades — which is why ISTA
   calibrates on code+agentic+vision together; we would calibrate on
   code and terminal tasks.

### GLM-5.3-Flash pruned: why it doesn't fit (analysis 2026-12-14)

Facts: 320B total, **18B active per token**, 288 experts/layer in 42 MoE
layers (+3 dense layers, vision tower). Pruning reduces *total*
parameters, but **not active ones per token**: the router keeps picking
8 experts from those kept, and minimum traffic stays
18e9 × bits-per-weight/8.

- To stay within ~24 GB of pinnable RAM would require keeping ~78/288
  experts (AIQ2) or ~86 at AIQ1_S: 73% pruning, well beyond the already
  validated REAP50 (144/288). The existing REAP50 GGUF (patrickbdevaney)
  weighs **72.1 GB** in the smallest quantization (IQ3_M) — already
  2× our RAM.
- Traffic per token at IQ2: ~4.5 GB read from RAM/SSD even with a warm
  cache → physical ceiling ~4–6 tok/s (estimate from ~20 GB/s RAM
  bandwidth), against the ≥20 tok/s required (≤50 ms/token ⇒ ≤1 GB/token).
  Reducing top-k 8→2 halves routed traffic but breaks the trained
  computation further and still stays under target.
- Public experimental confirmation: the inference-optimization-playbook
  kept 108/288 experts with REAP (19–22/25 tasks vs 4–9 for frequency
  and random selection — REAP selection is decisive), but the pruned
  build on **4 GPUs gave 10.8 tok/s**: on one RX 6600 8GB it would be less.
- Verdict: pruning+quantizing GLM-5.3-Flash makes it *fit* on SSD
  (and barely in RAM), but not run at usable agent speed on this
  hardware. It stays out of the shortlist; the shortlist models have
  ~3B active, 6× less traffic per token.

## Other families from forums and benchmarks (2026-12-16 scan)

Search across benchmark aggregators and community forums (Reddit
r/LocalLLaMA, HF discussions) for families outside the shortlist that
fit 8GB VRAM + 32GB RAM with the MoE cache and could beat the anchors
on Linux/coding/agentic work. No downloads were made for this scan.

### Gemma 4 26B A4B (Google) — viable third preset candidate

- 26B total / 4B active MoE, multimodal; **supported in our pinned build**
  (LLM_ARCH_GEMMA4 + GEMMA4_ASSISTANT draft arch, src/llama-arch.cpp;
  `--spec-draft-model` also present in the pin, so the 0.5 GB MTP
  assistant draft file in the Unsloth repo is usable)
- Scores: Terminal-Bench 2.0 **42.9%** (independent gist comparison:
  Qwen3.6-27B dense 59.3, Qwen3.6-35B-A3B 51.5 in the same table — below
  both Qwen MoEs); LiveCodeBench v6 **77.1%** (Unsloth card)
- GGUF (Unsloth): UD-IQ2_XXS **9.9 GB** single file, UD-Q2_K_XL 10.5 GB,
  Q4_K_M not listed in smallest (Q4_0 ~15.6 GB per community guides)
- Published consumer-GPU speeds: RTX 3050 8GB (192 GB/s): **33.7 tok/s**
  generation with drafter at 0 context, decaying to 19.3 tok/s at 98k
  context (dev.to long-context test); RTX 4060 8GB: ~25 tok/s decode at
  64k (community report). Our RX 6600 (224 GB/s) sits between those two
  cards → estimated **~28–36 tok/s short-context** (projection from
  published measurements, not measured here): same class as Flint/Qwen4,
  not clearly faster — 4B active is 33–60% more traffic/token than
  Qwen4/Flint, partly compensated by the small file (more VRAM-resident).
  Mixed community reports on local quality (one strongly negative
  Reddit report on UD-Q4_K_M).
- Verdict: plausible third preset if a Google-family option is wanted;
  below Qwen4 on TB 2.0, above on LCB. Needs a local bench before adoption.

### Tiel-Coder-35B-A3B (community fine-tune of Ornith-1.5)

- 35B total / 3B active class (Ornith-1.5 base by peculiar-ragdoll;
  arch reuse is QWEN35MOE, present in our pin — `src/models/qwen35moe.cpp`;
  the GGUF-MTP files include an MTP head like Qwen4's)
- Base-model scores (Ornith-1.5 card via MindStudio summary):
  SWE-bench Verified **79** (Qwen3.6-35B: 73.4), Terminal-Bench 2.1
  (Terminus-2) **67.8** (Qwen3.6-35B: 52.5; Gemma 4 31B: 42.1),
  SWE-bench Pro 59.6. On the same chassis class as Qwen4 (35B/3B),
  Ornith-1.5 is the strongest published base we found for terminal/agentic work.
- Tiel fine-tune (author's local SWE-bench-Live, 25 tasks): solves 12
  at 8.6 min/attempt vs stock Qwen3.6-35B-A3B 8 at 5.5 min and
  Qwen3.8-27B dense 16 at 50.2 min; author claims +4 tasks over
  Ornith-1.5 itself. Small-sample, single-author evidence; an
  independent write-up argues most of the gain is prompt/template
  engineering ("the only new weight is a prompt").
- GGUF (peculiar-ragdoll/Tiel-Coder-35B-A3B-GGUF-MTP): UD-Q2_K_XL 12.7 GB
  (**author's own warning: 2-bit "gives up real ability, and struggles
  with agentic coding"** — do not use below IQ3), UD-IQ3_XXS 13.6 GB,
  UD-IQ3_S 14.1 GB, UD-Q3_K_XL 17.2 GB, UD-IQ4_XS 18.1 GB
- Fit: IQ3 experts ~11 GB pinned — comfortable; speed class = Qwen4
  (same chassis, est. ~30–36 tok/s here, projection)
- Verdict: tested and adopted as `tiel-coder-q3xl` (UD-Q3_K_XL, arch
  `qwen35moe`, draft-mtp). Measured RX 6600 (E54): ctx 229376, q4_0 KV,
  cache 2048, `-b 4096 -ub 1024`: **25.1 tok/s**, prefill 469 at 4.2k
  (300 at 64k), VRAM 7.5–7.7 GB, 32k and 64k needle 3/3, known-answers
  9/10. Cache 2560 at 196k gave 0/10 known-answers (rejected); ctx
  245760 with cache 1408 drops to ~20.4 tok/s.

### Trinity Mini (Arcee AI)

- 26B total / 3B active MoE (128 routed experts, top-8, +1 shared;
  arch afmoe — **supported in our pinned build**, LLM_ARCH_AFMOE),
  128k context, trained on 10T tokens (Datology partnership), tuned for
  reasoning (official GGUF card: "similar total token count to
  competitive instruction-tuned models")
- GGUF (arcee-ai official): IQ2_XXS **6.6 GB**, IQ2_S 7.6 GB,
  IQ2_M 8.5 GB, Q2_K 9.4 GB — smallest suitable model in this survey
- No published Terminal-Bench/SWE-bench scores found in this pass:
  quality unverified. Tested in E54 (ctx 98304, q4_0 KV, cache 3072,
  `-b 4096 -ub 1024`, `--swa-full`): 21.6 tok/s, prefill 513, VRAM
  7.5 GB. Heavy reasoner (known-answers 6/10 at 2048-token budget);
  long-context needle retrieval weak even with `--swa-full` (only a
  mangled last code at 32k, 0/3). **Removed 2026-12-19** (E55) from
  catalog, code and disk; do not retry.

### Synthesis for our hardware

1. **Flint 40B-A2.5B Q4_K_M** — best agentic candidate: specialized,
   consumer-GPU recipe already validated with MoE cache, build-supported,
   ~20 GB pinned RAM feasible, expected speed above threshold with margin.
2. **Qwen4-35B-A3B in Q4 (K_M/XL)** — quality upgrade of the same model
   already integrated; Q4_K_M to be measured at home before replacing
   the IQ3 default (pinned RAM ~27 GB: tight but with 8GB precedents).
3. **GLM-4.7-Flash / Qwen3.6-35B-A3B Q4_K_M** — solid alternatives,
   comfortable in RAM, below the anchors on available paired scores.
4. **Current Qwen4 IQ3_XXS** — historical: replaced by the IQ2 presets
   in E43 (30 tok/s measured back then, default until a better
   speed+quality measurement on our tasks).
- **Discarded after a local trial: Inkling 2 Mini** — 17.5 tok/s measured
  (looped compute-bound, no MTP): do not retry on this GPU.

## Theoretical limit & untried levers (search 2026-12-16)

Question: have we hit the hardware ceiling with the shortlist models, or
is more tok/s available on this RX 6600? (A dedicated research subagent
returned without sources — its tool session had no fetch access — so the
search was re-run directly against primary sources; numbers below are
ours unless cited.)

Bandwidth ceilings (projections from measured sizes):
- VRAM weight traffic at IQ2-class (~0.29–0.32 B/active-param): ~3B active
  ≈ ~0.9–1.0 GB/token → VRAM ceiling ~230 tok/s. PCIe miss path: measured
  cache stats on the running Flint server: decode hit rate 81.7%
  (60,560 hits / 13,552 misses), total miss upload 14.7 GB over the
  session ≈ 0.3 MB/token → ~10 µs/token at 32 GB/s. Neither caps 40 tok/s.
- Measured steady state is 33–35 tok/s (28–30 ms/token) vs ~18–20 ms/token
  of pure VRAM traffic → remaining ~10 ms/token is dispatch/sync overhead
  (~300+ graph nodes/token) and cache management. Conclusion: we are
  overhead-bound, not bandwidth-bound; 40 tok/s needs that overhead cut
  by ~15%, which no flag tested so far achieves.

Tested levers beyond the tuned defaults (all measured, E43 sweep):
- `--spec-draft-n-max 2/1` (Qwen4 MTP): 32.4 / 31.2 tok/s vs 34.1 uncapped
  — neutral-negative here (the +15% reported on a 3060 Ti/CUDA build
  does not transfer). The flag already exists in our pin
  (`common/arg.cpp:4223`).
- `--spec-ngram-map-k-size-n 2` (Flint): 14.7 tok/s — that knob is n-gram
  context size, not a draft cap; setting it destroys lookup quality.
  Do not use it as a cap.
- Threads 4/6/16, poll 100, ubatch variants, KV q4: all neutral-to-negative
  vs defaults (details in the E43 sweep tables).

Remaining lever of unknown gain: **upstream bump**. llama.cpp releases
reach b13358 (2026-12-15) vs our pinned b13083 — 275 builds. No missing
flag there (spec-draft-n-max already in our tree), but MoE-cache/Vulkan
fixes land frequently; expected gain unquantified, cost = rebase the
2 fork C++ files and re-run the gates (flake check + rehearsal class).

Models: no newer/better-fitting candidate found in this pass — Flint
v1.1 remains the latest Flint release; Qwen4 remains the newest
35B-class Qwen MoE. The shortlist above stands.

Sources: HF cards (API `?blobs=true` for sizes), benchlm.ai (paired
comparisons), omidsaffari.com (Qwen4), holon.run (local agentic suite),
datastudios/orcarouter (Qwen4 vs Qwen3.6), vdf.ai and
davidghatley.github.io (consumer-GPU recipes), Recursive/Thinking
Machines cards via MarkTechPost/Medium. Accessed: 2026-12-13/16.
