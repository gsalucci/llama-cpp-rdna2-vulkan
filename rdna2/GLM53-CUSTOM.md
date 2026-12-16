# Custom GLM-5.3-Flash for the RX 6600 — feasibility, budget, plan

Owner goal (2026-12-14): adapt GLM-5.3-Flash to this machine **without
reducing active experts per token** (top-8 stays), pruning only the
experts useless for his domains (Linux, Go, Rust, Godot, Blender) and
quantizing afterwards. This file collects the numbers before any work.

## 1. Maximum usable budget (measured on this machine, 2026-12-13)

| Resource | Total | Usable for the model | Notes |
|---|---|---|---|
| RAM | 32,017 MiB | **~24 GB pinnable** comfortably (~26 GB at the limit) | OS+desktop apps ~6 GB; ZFS ARC/pagecache shrinks under pressure |
| VRAM | 8,176 MiB | ~6.4 GB free at rest | desktop/compositor ~1.7 GB occupied |
| SSD | 183 GB free | model file up to ~100 GB no problem | one-time read at startup + ngram pagination |
| GPU PCIe | 4.0 x16 @16.0 GT/s (~32 GB/s theoretical, verified in sysfs 2026-12-16) | cache-miss uploads | the link is not the measured bottleneck: VRAM bandwidth (224 GB/s) is |
| RAM bandwidth | ~20 GB/s assumed | expert traffic on miss | **unmeasured assumption** (dual-channel DDR4 class) |
| CPU | Ryzen 7 5700X, 16 threads | orchestration + optional CPU miss compute | |

## 2. The starting model

GLM-5.3-Flash (Z.ai): **320B total / 18B active per token**, 42 MoE layers
with **288 routed experts + 1 shared** per layer, top-8, FFN width 2048,
3 dense layers, separate vision tower. Full-model scores:
Terminal-Bench 2.1 **84.3%**, DeepSWE 63.4 (official card).

An existing pruned version: **REAP50** (patrickbdevaney, 288→144 experts/layer,
top-8 unchanged): smallest GGUF = IQ3_M at **72.1 GB** — already beyond
this machine's RAM.

## 3. The math: fitting RAM vs running at ≥20 tok/s

Pinned experts: the expert fraction of ~320B is ~300B parameters
(estimate: dense/embed/vision ~20B). At different quantizations, to stay
within ~24 GB of pinned experts you must keep:

| Expert quant | Full file (288 exp) | Experts kept for ≤24 GB pinned | Pruning |
|---|---|---|---|
| IQ3 (~3.4 bpw) | ~127 GB | ~54/288 | −81% |
| IQ2 (~2.35 bpw) | ~88 GB | ~78/288 | −73% |
| IQ1_M (~1.9 bpw) | ~71 GB | ~97/288 | −66% |

(full file at IQ2 ≈ 88 GB + dense; public GGUF totals confirm the order:
UD-IQ1_S full 93.1 GB, REAP50 at IQ3_M 72.1 GB with half the experts.)

**Speed (top-8 unchanged, as requested):** actives stay 18B/token in
every scenario. Traffic per token at IQ2 ≈ 18e9 × 2.35/8 ≈ **5.3 GB**
read from RAM/SSD; even assuming generous VRAM-cache hits, effective
RAM traffic stays ~2.5–3.5 GB/token → **ceiling ~6–8 tok/s in generation**
(estimate from bandwidth, not a measurement) and prefill limited by
per-batch uploads (~20 tok/s on the order of 512 tokens). Below the
interactive-agentic usability threshold (≥20 tok/s) **regardless of
pruning**: pruning reduces footprint, not active traffic.

**Expected quality from pruning:** from the REAP ablation on
GLM-4.7-Flash (vLLM/Red Hat): at −25% experts standard-task quality is
~98–100% recovered but reasoning already drops (GPQA recovery ~85%);
at −50% recovery is 83–85% standard and **reasoning 28–37%** (GPQA).
Our target (−66…−81%) is beyond the studied range: severe degradation
expected on general reasoning, mitigable only on the chosen calibration
domains (that is the point of the custom build).

## 4. Domains not to prune (from the owner's GitHub repositories)

Accounts: `gsalucci` + `skea999` (verified via API, 2026-12-14).
Godot/Blender: no public repos found (owner-stated interest;
`~/.config/blender` present locally).

**Primary — experts for these domains must be kept by construction**
(dedicated calibration + protected quota per domain):

- **Linux systems**: shell/bash, systemd, packaging (Alpine aports,
  Void xbps, Debian), kernel/boot (cmdline.d), Wayland/niri, networking
  (wireguard, nginx, docker) — repos: feralos, feralos-aports,
  assemble-cmdline, voidlinux-xbps-cache-proxy, ipad-second-screen
- **Go**: feralos (Go rewrite), assemble-cmdline, feralos-dbus-audit,
  feralos-dbus-nix-resolve
- **Rust**: ursine, feralos-assistant, desktop-settings (iced GUI),
  execfilter, log-notify
- **C/C++ systems**: this llama.cpp fork, embedded/reverse engineering
  (h713-projector-root, kindle/ipad toolchains)
- **Python**: HoTSPyBot (OpenCV), automation tooling
- **Godot**: GDScript + GDExtension C++ (owner-stated; corpus from
  official Godot docs/examples)
- **Blender**: bpy API, scripting, nodes/geometry (owner-stated;
  corpus from official Blender docs/examples)

**Secondary — keep a quota, do not zero out:**

- Web frontend/backend (Vue/TypeScript/Node, RTMP streaming, Spring Boot):
  streamplatform, budgetApp, redsen-interview
- General reasoning + Italian/English: a general calibration slice so
  chat outside the domains does not collapse

**Never prune (structural):** shared expert, dense layers, router,
embeddings, vision tower/mmproj.

## 5. How to do it (REAP method, adapted)

1. **Calibration**: corpus from the repos above (real code, not generic
   data): samples of 512–4096 tokens from Go/Rust/shell/C++/Python/
   GDScript/bpy + a general slice. The vLLM ablation shows **dataset
   choice matters ~10× sample count**: domain targeting is the value
   of the custom build.
2. **Profiling**: REAP saliency per expert = mean over calibration tokens
   of `router_weight × ‖expert_output‖`, per layer (method in
   arXiv:2510.13999; upstream tool `tools/moe-pruning/` in recent
   llama.cpp — **absent from our pinned b13083 tree**: a counting patch
   in `build_moe_ffn` in the fork is needed, or a port of the tool;
   the upstream tool is Python, banned by our rules for code we write →
   implement in C++ in the fork or in Go).
3. **Per-domain keep-lists**: union of top experts per primary domain
   (not only the global ranking), target ~78–97 experts/layer depending
   on the chosen quantization (table §3), top-8 unchanged.
4. **Slicing**: remove expert rows from `ffn_gate/up/down_exps`,
   remap router rows `ffn_gate_inp`, patch `expert_count` metadata.
   On quantized tensors blocks are per-row: safe. Recommended starting
   point: the existing REAP50 as method validation at −50%, then push
   further only if quality holds.
5. **Quantize after pruning** (never before): experts at target
   IQ2/IQ1_M, dense at Q4/Q6 (never pruned nor over-compressed).
6. **Validate before replacing any default**: perplexity on held-out
   domain text, repo known-answers (`harness/known-answers/`), real
   coding smoke tasks (a Go patch that compiles, a Rust crate that
   compiles, a GDScript, a bpy script) against current Qwen4 IQ3.
7. **Serving**: same MoE-cache flags (`-cmoe -lm none
   --moe-cache-mib 3072`, ctx 65536, q8_0 or f16 KV depending on the
   quality/speed calibration).

## 6. Verdict

- **Technical feasibility: yes.** Method and tooling exist (REAP,
  published REAP50, moe-scalpel), our build already supports similar
  architectures and the MoE cache.
- **≥20 tok/s speed: no** (estimate from §3 math: ~6–8 tok/s generous,
  prefill ~20 tok/s). With top-8 intact — owner's constraint — traffic
  per token does not drop below ~2.5 GB effective.
- **Generalist quality: no** at −73% experts (reasoning expected severely
  degraded). It does make sense as a **domain specialist** (its primary
  domains survive by construction through calibration), for offline or
  supervised use, not as the main agent.
- The operating shortlist remains **Qwen4 / Flint** (~3B active; Inkling
  2 Mini discarded after a local trial at 17.5 tok/s, see MODELLI.md):
  it is the class that exceeds 20 tok/s on this machine with margin.

Sources: HF cards (API `?blobs=true` for sizes), vLLM/Red Hat REAP
ablation, inference-optimization playbook, REAP50 card
(patrickbdevaney), GitHub repos gsalucci/skea999. Accessed: 2026-12-13/14.
