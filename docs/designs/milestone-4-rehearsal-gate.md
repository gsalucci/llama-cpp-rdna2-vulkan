# Milestone 4: the rehearsal gate on the Medion box

*   **Author:** Giancarmine Salucci (design reviewed by six passes of the Elephant-Goldfish Model, then a resolve pass over 34 findings and one re-audit whose three majors were fixed)
*   **Status:** Approved
*   **Date:** 2026-12-09

--------------------------------------------------------------------------------

## Context (read this first)

This document is read cold, so the machinery is defined here rather than assumed.

*   **x570** is the development machine (an AMD Ryzen workstation, 62 GiB of memory). It holds this repository and runs the gate drivers. It never loads the model (MISSION.md:58-59).
*   **Medion** is the remote compute server. A **box** is a podman container on Medion, created by the `medion` command (a wrapper around the `box` tool: `medion` execs `box --host medion`). Boxes are **recreated between calls**: `/cache` is a shared directory that survives recreation (the model files live in `/cache/models`), while `/job` is box-specific and dies with the box, and `/nix` is ephemeral. A box expires after 30 idle minutes. `--gpu` attaches the host's NVIDIA card (an RTX 2080, 8 GB); `--pod <name>` names the box so repeated calls reuse it; `--detach` runs long work in the background, writing `/job/runs/<id>.log` that ends with `EXIT <code>`; `medion pull <path> --to <folder>` copies a box file back to x570.
*   **The model** is Qwen4-35B-A3B (35 billion parameters, 3 billion active per token), a mixture-of-experts model with 41 blocks (40 trunk plus 1 multi-token-prediction block), built in the IQ3_XXS quantization across two shard files. The 20.27 GiB n-gram table (called "PLE" in the model file and in harness/memplan.ts) is the second shard.
*   **The nine checks** come from MISSION.md:213-224: the model loads; card memory stays under the plan's number (read from llama.cpp's memory logger and from nvidia-smi); every known-answer prompt is correct at temperature 0; the Kullback-Leibler (KL) divergence of `llama-perplexity` against a processor-only reference stays under a threshold this milestone sets and freezes; the long-context prompt finds its buried fact; the image prompts are read with the projector on the processor; the graph-split count shows no operation outside the routed experts on the processor; speculative decoding with the model's own multi-token-prediction (MTP) layer produces the same text as without it; and the NVIDIA-versus-RADV driver-overhead difference is written down with a kept margin. (RADV is Mesa's open-source Vulkan driver for AMD cards.)
*   **The milestones** are numbered 0 through 8 in MISSION.md. Milestone 0 laid the repository and harness stubs; milestone 1 verified the model and built the Vulkan closure; milestone 2 compiled the fork on an AMD shim; milestone 3 produced the memory plan (rdna2/memplan.md); **milestone 4 is this rehearsal gate**; milestones 5 through 8 are the baseline, the speed projection, the flake, and the final report, all still stubs.

## Overview

Milestone 4 proves the llama.cpp fork runs the real Qwen4-35B-A3B model (IQ3_XXS build) on a machine with an 8 GB graphics card, before any claim about the RX 6600 (the AMD card the mission targets, which nobody can reach). The run happens in a Medion box: a podman container recreated between calls, with an RTX 2080 (8 GB, NVIDIA), a system-memory cap, and a /cache directory that survives recreation. The model files are already in the box's /cache/models.

**Owner directive (2026-12-09): speculative decoding ships ON by default, via the model's own multi-token-prediction (MTP) head.** The shipped configuration is the milestone 3 plan's flags plus `--spec-type draft-mtp`. The model carries its own MTP layer (block 40 of 41, `nextn_predict_layers=1`), so no separate draft model is needed: the draft context is built against the target model itself (common/speculative.cpp:3278-3290). The rehearsal proves the shipping configuration loads, stays inside the card budget including the draft context's caches, and produces byte-identical text to the plain configuration (the same flags without `--spec-type draft-mtp`) at temperature 0.

**Owner targets (2026-12-09): at most 20 GB of system memory, at most 7 GB of video memory.** The card budget stays the frozen 7.0 GiB (MISSION.md:210 already assumes the card drives a display and the driver takes memory, so the full 8 GB is never assumed available; the owner's "7 GB" re-affirms that figure, and the plan's 5.00 GiB card usage fits under either the decimal or the binary reading). The system budget tightens from the mission's 24 GiB to the owner's 20 GB, read as decimal gigabytes (20 GB = 18.6 GiB), the stricter of the two readings, so the frozen number can never exceed the owner's cap under either interpretation (thresholds.md:1 permits stricter-only changes; the plan's 13.75 GiB system upper bound fits under 18.6 GiB). Because a 24 GiB cap cannot be enforced on the 32 GB target system without starving the rest of the system, the 20.27 GiB n-gram table is streamed from the solid-state drive on demand rather than held resident: this fork's lazy mode does exactly that by default (AUTO streams tensors marked for lazy reading and larger than 4 GiB when mmap is active, src/llama-model-loader.cpp:1500-1502 and :1191-1192), and the probe phase confirms the "lazy read enabled" log line for the n-gram table tensor.

The gate replaces the milestone-0 stub `harness/gates/rehearsal.sh` and checks the nine things MISSION.md:213-224 names, with the shipping configuration (MTP on) as the configuration the memory and load checks measure.

Deliverables: the gate script (exit 0 on pass, logs under rdna2/gate-runs/), the frozen divergence threshold in harness/thresholds.md, the frozen split allowlist, the recorded draft acceptance rate, the written note on the NVIDIA-versus-RADV driver overhead with a kept margin, an entry in rdna2/EVIDENCE.md, and an update to rdna2/STATE.md.

## The Problem

Nobody can reach the RX 6600. Every claim the mission makes about the target card is a projection until a real 8 GB card runs the real model with the real flags. The Medion box (RTX 2080, 8 GB) is the only 8 GB NVIDIA machine available; the rehearsal there proves the plan's memory numbers, the known answers, the divergence bound, the split behaviour and the MTP path on an 8 GB card, which matches the target's memory budget but not its architecture. The milestone also sets the divergence threshold the later gates freeze, and records the draft acceptance rate the milestone 6 speed projection consumes.

Two facts the mission text gets wrong were measured and are recorded here:

*   The box's per-container memory cap is 12 GiB (the boxd default `--memory 12g --memory-swap 16g`), not the 24 GiB MISSION.md:73,159,214,292 states. 24 GiB is the host build-group cap. The gate reads the actual cap at run time and the discrepancy is documented in EVIDENCE.md; the owner decides whether to raise the boxd limit.
*   `nvidia-smi` runs in the box image (measured 2026-12-09: it reports the RTX 2080, 8192 MiB total, driver 595.112.07). The NVIDIA Management Library (libnvidia-ml.so.1) is present and on the loader path. Card usage is read with `nvidia-smi --query-gpu=memory.used,memory.total` plus `nvidia-smi --query-compute-apps` for the per-process list, alongside llama.cpp's own memory logger. (An earlier draft assumed nvidia-smi was not executable; that was the debian image, not the nixos/nix box this milestone uses.)

## Goals

1.  `harness/run-all.sh rehearsal` exits 0, with logs in rdna2/gate-runs/ and an EVIDENCE.md entry per claim (date, exact command including the medion invocation and run id, where it ran, decisive output lines copied verbatim).
2.  The divergence threshold measured, set and frozen in harness/thresholds.md with its derivation and margin justification, replacing the "NOT YET SET" section.
3.  The shipping configuration (plan flags plus `--spec-type draft-mtp`) proven: model loads, card memory inside the 7.0 GiB budget including the draft context's caches, known answers correct at temperature 0, byte-identical text to the plain configuration.
4.  The draft acceptance rate recorded (thresholds.md "Other frozen numbers" section) as a milestone 6 projection input, measured on the known-answer prompts and one code prompt, with per-prompt rates recorded and the sample labelled.
5.  The written note on the NVIDIA-versus-RADV driver overhead with a kept margin, referenced from EVIDENCE.md.
6.  The memory-plan cross-check: llama.cpp's own load-time buffer-size lines compared against rdna2/memplan.md's numbers, plus measured compute-buffer sizes recorded for milestone 5. The plan's 13.75 GiB system upper bound is re-verified against the owner's tightened 20 GB (18.6 GiB) target by re-running the memory-plan gate with the tightened budget.
7.  A probe phase that settles every unverified unknown before the gate run (listed under Open Questions), each probe cheap and foreground (not detached, so output is captured directly), sharing one box.

## Non-Goals

1.  No RX 6600 speed numbers: every speed figure stays "projected" (MISSION.md:294); Medion timings stay labeled as Medion numbers, never RX 6600 numbers.
2.  No switching the cache type to q8_0: allowed only after the threshold is set (rdna2/memplan.md:12-13).
3.  No milestone 5 baseline work and no milestone 6 optimization work; the acceptance-rate measurement feeds milestone 6 but does not act on it.
4.  No full run-all.sh green: that requires the milestone 6 and 7 gates to be implemented (both are stubs today); milestone 4's pass is the single-gate invocation `harness/run-all.sh rehearsal`.
5.  No new divergence tooling, no checkpoint/resume machinery, no lock/queue around medion.
6.  No loosening of any frozen number; the known-answer set may only gain entries (a 131,072-token buried-fact prompt would be an addition with an EVIDENCE entry, never a replacement of KA-10/KA-11).
7.  No separate draft model: the model's own MTP head is the drafter (owner directive).

## Open Questions

Settled from source during drafting (no longer open):

*   **Scheduler-debug verbosity**: settled. The GGML_SCHED_DEBUG output goes through GGML_LOG_DEBUG (ggml/src/ggml-backend.cpp:1438-1465). The fork overrides the ggml log callback in common_init (common/common.cpp:415, `llama_log_set(common_log_default_callback, NULL)`, routing through src/llama-impl.cpp:54-55), and the callback drops debug-level messages below verbosity 5 (common/log.cpp:561-566; the default threshold is LOG_DEFAULT_LLAMA = 3, common/log.cpp:17; LOG_LEVEL_DEBUG = 5 at common/log.h:24, LOG_DEFAULT_DEBUG at common/log.h:31). The split-check run needs `-lv 5` plus `GGML_SCHED_DEBUG=2`.
*   **Command-line interface versus server for speculative decoding**: settled. llama-cli with no `--server-base` spawns an in-process server (tools/cli/cli-context.cpp:99-133), so speculation works through the command-line interface; the gate uses llama-server directly because it prints the per-request `draft acceptance =` line (tools/server/server-context.cpp:832-834) and serves many prompts from one load.
*   **MTP draft context memory**: settled as a formula, measured on the MTP-on run. The draft context replicates the target's context size (common/speculative.cpp:3251) and shares the model weights (`shares_model = !has_draft`, common/common.cpp:1265), adding the MTP block's attention and indexer caches (the indexer is the model's sparse-attention index): roughly 2,560 bytes per token times 131,072 = 0.31 GiB of card memory, plus compute buffers. Measured, not assumed.
*   **Build provisioning**: settled, with a correction. The rebuild ran (run 20261209-183253-dfeb, EXIT 0, about 5 minutes, dependencies substituted from cache.nixos.org); the closure (llama-cpp-vulkan plus its runtime paths) carries llama-server, llama-cli, llama-perplexity, llama-mtmd-cli and libggml-vulkan.so, with no ROCm or HIP paths. The closure tar does not survive box recreation (`/job` is box-specific), so it is provisioned into `/cache/vulkan-store` (shared, survives recreation); the gate body extracts it idempotently and rebuilds via `harness/build-vulkan.nix` (proven, ~5 minutes) if absent. The path count and tar size are measured for the new closure, not carried from milestone 1, and an EVIDENCE.md entry records the build run and the closure inventory including llama-server (probe P2 verifies llama-server presence).
*   **Bitmap (BMP) support for the image prompts**: settled. stb_image handles BMP files that are neither 1-bit nor run-length encoded (vendor/stb/stb_image.h:44), loaded via stbi_load_from_memory (tools/mtmd/mtmd-helper.cpp:464); the generated 24-bit files match. The note at prompts.tsv:22 can be removed once this is verified.
*   **N-gram table solid-state-drive streaming**: settled. The fork's lazy mode (AUTO, the default) streams tensors marked TENSOR_READ_LAZY and larger than 4 GiB from disk on demand when mmap is active (src/llama-model-loader.cpp:1500-1502 marks, :1191-1192 size filter); the 20.27 GiB n-gram table is marked (src/models/qwen4exp.cpp:218), so streaming is the default behavior. Two causes can make the "lazy read enabled" line absent: lazy mode off (fixed by `-lzm on`) or mmap unavailable (src/llama-model-loader.cpp:1196-1200 warns "mmap is not available, so tensor ... is loaded into RAM in full"; `-lzm on` does not fix that). The body greps for both and fails with the matching instruction.
*   **Reference-text length**: settled from source. The text must tokenize to at least 2 × n_ctx tokens (tools/perplexity/perplexity.cpp:478-483), so at `-c 4096` it must be at least 8,192 tokens. Frozen now at ~9,000-10,000 tokens; the speed probe only confirms wall-clock, it does not move the frozen length.

Still open, settled by the probe phase before gate code is written:

*   **Question 1 (cap enforcement)**: the box's actual memory cap at run time and whether the model survives it. The in-box script reads /sys/fs/cgroup/memory.max; the tiny-load probe watches memory.current, memory.peak and out-of-memory event counts. If the cap kills the run, the milestone blocks per MISSION.md:40-41 rather than working around it. (Settled by probe P4.)
*   **Question 2 (add-end-of-sequence assertion)**: perplexity.cpp:456 and :1738 assert `!llama_vocab_get_add_eos(vocab)`. If the IQ3_XXS file sets that tokenizer property, the KL check crashes at startup. The assertion lives only in the perplexity tool, so the probe must invoke llama-perplexity (not llama-server) to settle it. (Settled by probe P4, which adds a minimal llama-perplexity invocation.)
*   **Question 3 (GPU visibility and card-memory reading)**: whether the Vulkan installable client driver is visible in a `--gpu` box, whether NVIDIA_DRIVER_CAPABILITIES=all is needed, and whether nvidia-smi reports card memory. (Settled by probe P1; measured 2026-12-09: the driver is visible, nvidia-smi runs.)
*   **Question 4 (prompt-processing speed)**: timed short prompt processing and generation; extrapolates the KL-run and long-context costs and decides whether a 131,072-token prompt-processing run is feasible (the frozen long-context length is 131,072 tokens but the frozen known-answer long-text files are roughly 6,000-15,000 tokens). (Settled by probe P7; it confirms wall-clock, it does not move the frozen reference-text length.)
*   **Question 5 (vocabulary size)**: affects only the logits-file size estimate. Read from the first reference run's log during the gate. (Not probe-settled; it is read from run A's log.)

## Critical User Journeys (CUJs)

### CUJ 1: the probe phase settles every unknown

*   **Given**: the repository on x570, Medion reachable, the closure tar in /cache/vulkan-store, the model files in /cache/models.
*   **When**: the probes run, each cheap and foreground, sharing one `--pod` box: P1 (GPU visibility and card-memory reading), P2 (llama-server present in the provisioned closure), P4 (tiny load: cap enforcement, add-end-of-sequence assertion, first memory-logger and scheduler-debug output), P5 (known-answer smoke including one image via the server API), P7 (speed). (Provisioning and model-cache checks are folded into the body's startup, not separate probes: the closure existence check and the model-file verification happen at body start, and the load is the integrity check. The threshold measurement is runs A and B, a pre-gate phase, not a probe.)
*   **Then**: every Open Question is answered with a measured fact (P1 settles Question 3, P4 settles Questions 1 and 2, P7 settles Question 4, Question 5 is read from run A's log); the split allowlist is derived from the phase-3 MTP-on scheduler-debug output; nothing model-sized lands on x570.

### CUJ 2: the divergence threshold is measured and frozen before the gate runs

*   **Given**: the probe phase passed; the reference text committed.
*   **When**: two processor-only llama-perplexity runs at identical `-c 4096`, in a pre-gate measurement phase (their own box runs, before the gate): (A) saves the reference logits to /cache/m4/ref.kld; (B) runs against A's base (the self-noise measurement). Run C (the card run) is not part of this phase.
*   **Then**: the self-noise 99th percentile (p99) is recorded (it measures 0, confirming the processor path is deterministic); the threshold (p99 plus a margin of 5e-4, justified from the correctness gate's per-operation tolerance budget) is written into harness/thresholds.md with an EVIDENCE.md entry; the threshold is frozen. The gate fails loudly (prints a clear FAIL message and exits nonzero) while the threshold is unset.

### CUJ 3: the gate run proves the shipping configuration

*   **Given**: the frozen threshold; run A's reference logits cached in /cache/m4; the closure extracted; one detached medion GPU run.
*   **When**: `harness/run-all.sh rehearsal` runs the thin driver on x570, which launches the in-box body; the body runs run C (the card perplexity run against the cached base), the plain configuration and the MTP-on configuration (llama-server, one load each), the split-check run on the shipping (MTP-on) configuration, and the memory observations.
*   **Then**: all nine checks pass, with check 4's evidence coming from run C's KL statistics against the cached base; logs land under rdna2/gate-runs/; the EVIDENCE.md entry and STATE.md update are written; the branch merges.

### CUJ 4: the MTP comparison and acceptance rate

*   **Given**: the plain run's text for the known-answer prompts and one code prompt.
*   **When**: the MTP-on run re-executes the same prompts at temperature 0 (`--spec-type draft-mtp`), with `--parallel 1` and a fixed sequential prompt order frozen in the shipping command line so the comparison does not hinge on batching shape.
*   **Then**: the text is byte-identical to the plain run (the pass condition); the draft acceptance rate is recorded in harness/thresholds.md's "Other frozen numbers" section as a milestone 6 input, with per-prompt rates and the sample labelled; the MTP-on card-memory delta and the MTP-on system-memory delta are recorded separately from the plain run's numbers.

--------------------------------------------------------------------------------

## Technical Plan (Architecture)

### Provisioning

The closure is provisioned into `/cache/vulkan-store` (shared, survives recreation), not `/job` (box-specific, dies with the box). The gate body extracts it idempotently: if the closure path in `/cache/vulkan-store/path.txt` is missing from /nix/store, `tar -C / -xf /cache/vulkan-store/closure.tar`; if the tar is absent, rebuild via `harness/build-vulkan.nix` (proven, ~5 minutes, `--image nixos/nix` pinned on every medion call that needs nix) and re-tar into /cache. The gate logs the closure path and the build provenance (run id, source commit) in every evidence entry. Probe P2 verifies llama-server is present in the closure before the gate.

### Gate shape: thin driver on x570, fat body in the box

run-all.sh invokes gates as bash scripts from the repo root on x570 and captures stdout into rdna2/gate-runs/<stamp>/<gate>.log (harness/run-all.sh:9-10,30,36). The rehearsal gate therefore runs on x570 and drives medion itself.

*   **Driver** (`harness/gates/rehearsal.sh`, replaces the stub): checks the frozen threshold is set (else FAIL loudly, per thresholds.md:14); launches one detached medion GPU run (`medion --gpu --pod m4 --image nixos/nix --detach sh -c '...'`); polls /job/runs/<id>.log for `EXIT <code>` with a bounded poll (a poll-timeout verdict is a clear FAIL, never an infinite wait); pulls the artifacts with `medion pull /job/src/m4-artifacts --to rdna2/gate-runs/<stamp>/ --pod m4`; applies the pass criteria on x570; prints the verdict line. House conventions: bash with `set -u`; inputs located by environment override, then recorded path files, then a glob search, then an actionable FAIL message (the pattern in harness/gates/correctness.sh:47-53); accumulate a fail flag; gate on exit codes, never on a pipe (MISSION.md:83).
*   **Body** (`harness/rehearsal-body.sh`, synced with the repo, runs in the box): extracts or rebuilds the closure from /cache; runs the phases below; writes per-check logs and the answers artifact under `/job/src/m4-artifacts/` (a git-ignored path, so they survive sync); exits with a fail flag.

### Run topology (A and B before the gate; the gate re-runs only C)

The 15.5 GB shard-1 load dominates; a llama-server with the plan's flags serves all prompts instead of 14 or more reloads. The three perplexity runs are split across the gate boundary so the threshold is frozen before the gate launches:

The three perplexity runs share one flag block and differ only in backend and logits handling. Shared: `-m /cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf -c 4096 -f <the frozen reference text> --temp 0` (perplexity is teacher-forced, so temperature 0 is a no-op there, recorded for consistency; the model file is read from /cache/models). Backend: runs A and B use `-ngl 0` (processor-only, every layer on the CPU); run C uses the plan's `-ngl 42 -cmoe` (the card). Logits: run A adds `--save-all-logits /cache/m4/ref.kld`; runs B and C add `--kl-divergence --kl-divergence-base /cache/m4/ref.kld`.

*   **Pre-gate measurement (CPU-only, before the gate)**: run A (processor-only, `--save-all-logits /cache/m4/ref.kld`, cached by a key file of build identity plus text hash plus n_ctx plus n_vocab) and run B (processor-only against A's base, the self-noise measurement). These freeze the threshold. Run B is never re-run (its result is frozen and degenerate: two deterministic processor runs measure exactly 0).
*   **Phase 1 (in the gate run): run C, the card run**: the plan's `-ngl 42 -cmoe` at `-c 4096` with `--kl-divergence --kl-divergence-base /cache/m4/ref.kld` (run C reads A's cached base; it does not save logits). The configuration is plain: llama-perplexity has no speculative path (perplexity.cpp:2000 and :2031 call common_init and common_init_from_params; `--spec-type draft-mtp` would be silently ignored), so check 4 measures the plain configuration, not the MTP-on one. Perplexity loads its own context, so no server load is needed for it. Check 4 compares run C's 99.0% KLD (p99) against the frozen threshold.
*   **Phase 2 (in the gate run): main GPU run (llama-server, plan flags, memory logger on)**: the plain configuration first (load check, known answers, images, long context), then the MTP-on configuration (`--spec-type draft-mtp`, load check, card memory including the draft context, system memory including the MTP block's routed experts, the known-answer and code-prompt re-run for the text comparison, the acceptance rate). The two configurations run sequentially: two live contexts would double card caches on an 8 GB card. GGML_VK_MEMORY_LOGGER rides this run; nvidia-smi samples card usage around it.
*   **Phase 3 (in the gate run): split-check run (short, separate)**: a text-only prompt (so the projector never enters the graph) on the shipping (MTP-on) configuration, with `GGML_SCHED_DEBUG=2` and `-lv 5`; the `## SPLIT` lines and per-node backend assignments are parsed against the frozen allowlist. The allowlist is derived from this MTP-on run, so it contains the MTP-graph node names (blk.40, nextn tensors, graph_mtp); a plain-graph allowlist would false-fail the shipping configuration. Kept separate from phase 2 to avoid flooding the main run's log.

```text
x570 (gate driver)                     Medion box (--gpu, pod m4)
------------------                     ---------------------------
pre-gate (CPU box, before gate):
  run A: perplexity --save-all-logits -> /cache/m4/ref.kld (cached)
  run B: perplexity self-noise        -> threshold frozen (p99=0 + margin 5e-4)
gate run:
  run-all.sh rehearsal
    -> rehearsal.sh (driver)
         check threshold frozen ---------> closure extract (idempotent, from /cache)
         medion --detach ---------------->  Phase 1: run C (card perplexity vs cached base)
         poll /job/runs/<id>.log             Phase 2: llama-server plain
         medion pull artifacts                llama-server MTP-on
         apply pass criteria on x570         Phase 3: split-check run (MTP-on)
         verdict line                        per-check logs under /job/src/m4-artifacts
                                              nvidia-smi card-usage samples
```

### The frozen shipping command line

Read from one place (a flags block in the body script, sourced by every run), not duplicated:

```
llama-server -m /cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
  --mmproj /cache/models/mmproj-Qwen4-35B-A3B-BF16.gguf \
  --no-mmproj-offload -ngl 42 -cmoe -c 131072 --parallel 1 \
  [--spec-type draft-mtp for the shipping run]
```

*   The n-gram table shard loads automatically from the split-file pattern (src/llama-model-loader.cpp:600-635) when shard 1 is given.
*   The mixture-of-experts cache stays disabled (default 0, common/arg.cpp:2764-2765): an enabled cache keeps hot experts on the device, which would move both the card-memory number and the split check.
*   `--parallel 1` is frozen so the byte-identical text comparison does not hinge on batching shape; temperature 0 is sent per request (server sampling default is 0.8); the seed is fixed per request for reproducibility (temperature 0 makes generation greedy, so the seed does not change the text, but it is recorded).
*   Batch sizes stay at the shipped defaults; they drive the compute buffers, which the memory logger measures (milestone 5 records them).
*   Environment: `GGML_VK_MEMORY_LOGGER=1` on the phase-2 run; `GGML_SCHED_DEBUG=2` plus `-lv 5` on the phase-3 run; `NVIDIA_DRIVER_CAPABILITIES=all` if probe P1 says the driver needs it.
*   Load mode stays at the default (auto, which means mmap) and lazy mode stays AUTO: the 20.27 GiB n-gram table is marked for lazy reading and larger than 4 GiB, so it is streamed from the solid-state drive on demand instead of held resident (src/llama-model-loader.cpp:1500-1502, :1191-1192). The body greps for the "lazy read enabled" line and for the mmap-unavailable warning; if the line is absent it fails with the matching instruction (`-lzm on` if lazy mode was off, or a hard fail if mmap is unavailable).

### The nine checks and their pass rules

1.  **Model loads (shipping configuration)**: the MTP-on server run reaches ready state and serves a request; the plain run too. Pass: both ready, no error lines.
2.  **Card memory**: gate on model-attributable usage, not raw whole-card usage. Sample `nvidia-smi --query-gpu=memory.used` before load and during the run; take the delta attributable to the model (subtract foreign processes from `nvidia-smi --query-compute-apps`); hard fail that against the 7.0 GiB budget (the owner's target, at most 7 GB of video memory). Residual ambiguity, flagged for the owner: 7.0 GiB is the binary reading; the owner's "7 GB" could mean 6.5 GiB decimal, and the plan's 5.00 GiB fits either, so this milestone never reaches the 6.5-7.0 GiB band, but a stricter decimal cap would be 6.5 GiB. Record whole-card usage and llama.cpp's logger device total separately (the logger has no peak field; derive the peak from the maximum "Total device:" line, ggml-vulkan-debug.cpp:78,94). Cross-check the plan's 5.00 GiB weights-plus-caches number against llama.cpp's load-time buffer-size lines. Record the MTP-on run's card delta over the plain run separately (~0.31 GiB expected for the draft context's caches). MISSION.md:292's "more card memory than the plan says" is enforced against the 7.0 GiB budget, with both numbers recorded.
3.  **Known answers**: all 14 prompts at temperature 0; the matcher (harness/match-answers.ts) implements prompts.tsv:24-25 literally: trim, case-insensitive; a numeric answer may carry surrounding text only if the number appears as a whole token (expected `391` must not match answer `3910`, so a bare substring test is forbidden; use token equality or a word-boundary match); raw answers recorded in the evidence. The body writes `/job/src/m4-artifacts/m4-answers.jsonl` (one `{id, answer}` per prompt); the driver pulls it; the matcher reads it plus prompts.tsv.
4.  **Divergence threshold**: run C's KL statistics block must be present (the tool exits 0 even on failure, perplexity.cpp:1680-1694, 2078: the gate parses `====== KL divergence statistics ======` and the percentile lines, and fails when the block is absent; statistics print only with at least 100 samples, perplexity.cpp:1891); all three runs use identical `-c 4096` (the mismatch error at perplexity.cpp:1699-1702 does not halt: the gate greps for that error string); the card run's 99.0% KLD (p99) stays under the frozen threshold (5e-4), p99 against p99, matching the threshold's basis.
5.  **Long context**: KA-10 and KA-11 (the frozen buried-fact prompts) answer correctly, plus proof the 131,072-token caches allocate as planned (load-time lines). The pass rule is conditional (stricter-only): if the speed probe extrapolates a 131,072-token prompt run feasible inside the gate's time budget, the 131k buried-fact prompt is required; allocation proof alone never passes when the prompt is feasible.
6.  **Images**: the two BMP prompts read correctly with the projector on the processor (`--no-mmproj-offload`, `--mmproj`); served through the server's image API (`/v1/chat/completions` with an `image_url` data-URI, tools/server/README.md:1482-1483; probe P5 exercises the server API, not `llama-cli --image`). Fallback: per-image llama-cli, which adds two model loads (noted against the load bound).
7.  **Split counts**: at least one `## SPLIT` line and a nonzero node count (an empty log cannot pass); every processor-side node is in the frozen allowlist (harness/allowed-cpu-ops.txt, tensor `node->name` plus the backend bracket, name-plus-reason, following the allowed-spills.txt precedent with a real TAB): routed-expert operations (override regex `\.ffn_(up|down|gate|gate_up)_(ch|)exps`, common/common.h:1296), token-embedding row lookups and n-gram table lookups (processor by design, E20; src/models/qwen4exp.cpp:1376-1383). A processor-side node is one whose backend bracket lists CPU (not Vulkan). A shared expert (`*_shexp`, which does not match the override regex) appearing on the processor is a real failure. The allowlist is derived from the phase-3 MTP-on scheduler-debug output and re-derived only with an EVIDENCE entry.
8.  **MTP speculative decoding**: the MTP-on run's text is byte-identical to the plain run's at temperature 0 on the known-answer prompts and one code prompt (the pass condition); the draft acceptance rate is recorded (server's per-request line, server-context.cpp:832-834) in thresholds.md's "Other frozen numbers" section, with per-prompt rates and the sample labelled; the card-memory delta and the system-memory delta are recorded separately.
9.  **Driver-margin note**: the memory logger's device total versus the nvidia-smi whole-card usage delta (driver overhead plus compute buffers plus staging), plus the plan's 2.0 GiB card headroom (the figure is in E20, rdna2/EVIDENCE.md:219; the headroom reasoning is rdna2/memplan.md:63-66), written down and referenced from EVIDENCE.md. Documentation deliverable, not a gate assertion. Cites E21/TechPowerUp for the RX 6600 specs, not the contradictory E10.

### The system-memory cap

The in-box script reads /sys/fs/cgroup/memory.max at run time and records it; the run is flagged if it is not the box's measured default (12 GiB), and any mismatch with MISSION.md's 24 GiB is the documented discrepancy already in EVIDENCE.md, not a per-run flag. The owner's target is at most 20 GB of system memory (2026-12-09, tightening the mission's 24 GiB, read as decimal 18.6 GiB, the stricter reading); a 24 GiB cap cannot be enforced on the 32 GB target system without starving the rest of the system, so the envelope is what the box actually provides (measured per-box cap: 12 GiB) and the plan's system upper bound is checked against 18.6 GiB by the memory-plan gate re-run. Anonymous pages and file-cache pages are recorded separately (the container cap counts page cache; the 20.27 GiB n-gram table is streamed from the solid-state drive on demand by lazy mode, resident estimate 272 MiB, clean pages are reclaimable). The plan's 13.75 GiB system bound is recorded alongside, and the rehearsal's measured working set (plain and MTP-on, via cgroup memory.current and memory.peak) is compared against both the box cap and the 18.6 GiB target. The MTP-on run's system footprint includes the MTP block's routed experts (~0.29 GiB at IQ3_XXS), which the plan's bound excludes; if the cap kills the run, the milestone blocks per MISSION.md:40-41 and the owner decides whether to raise the boxd limit.

### The divergence threshold procedure (the self-noise degeneracy)

The written procedure (thresholds.md:16-18) measures exactly zero: two deterministic processor runs at temperature 0 of the same build produce identical logits, so the 99th percentile is 0 and the threshold collapses to the margin alone. That zero is itself a useful fact to record (it confirms the processor path is deterministic). The margin is pinned at 5e-4, justified from an independent source: the correctness gate's 5e-4 per-operation tolerance budget (the numerical deviation the project already accepts between backends), with the justification in EVIDENCE.md. The gate compares the card run's 99.0% KLD (p99) against the threshold, p99 against p99, matching the threshold's basis. The recorded alternative: redefine self-noise as CPU-versus-lavapipe (Mesa's processor-only Vulkan driver, real nondeterminism, different subgroup size), which deviates from thresholds.md:16-18 and needs an EVIDENCE entry; kept as the fallback if the margin-only threshold is judged too loose. The reference text is committed to the repo (the wikitext source commented in perplexity.cpp:297 is not on the download allowlist, MISSION.md:61-62), frozen with an EVIDENCE entry. Its length is constrained by source: the text must tokenize to at least 2 × n_ctx tokens (tools/perplexity/perplexity.cpp:478-483), so at the identical `-c 4096` used by all three runs it must be at least 8,192 tokens. It is frozen at ~9,000-10,000 tokens of plain prose, comfortably above the floor, short enough that two processor runs of a 35-billion-parameter model finish within the probe budget (the speed probe confirms wall-clock). The statistics floor (at least 100 samples, perplexity.cpp:1891) is met: 2,047 KL samples per chunk (the positions after the first half of the window, sized `(n_ctx - 1 - n_ctx/2) * n_chunk`, perplexity.cpp:1743) over two chunks, 4,094 in total. The logits file is roughly n_chunk × n_ctx × (n_vocab + 4) × 2 bytes of uint16 quantized log-probs (perplexity.cpp:521-525), so at n_chunk = 2 and a Qwen-class vocabulary (~151,936) about 2.5 GB; the size is vocabulary-dependent and settled by Question 5. It lives in /cache/m4/, never pulled into the repository.

## Risks and Mitigations

*   **Cap kill**: the box cap is 12 GiB, below the plan's 13.75 GiB system bound (a conservative upper bound; actual usage is lower because token embedding is counted whole and the n-gram table streams at 272 MiB resident). If the cap kills the run, the milestone blocks per MISSION.md:40-41 and the owner decides whether to raise the boxd limit. Mitigation: measure actual working set (plain and MTP-on) via cgroup memory.current and memory.peak.
*   **add-end-of-sequence assertion crash**: perplexity.cpp:456 and :1738 assert `!add_eos`; if the IQ3_XXS file sets that property, the KL runs crash at startup. Mitigation: probe P4 invokes llama-perplexity on a short text first; a crash means add_eos is set and the milestone blocks, a clean run means it is not set.
*   **Self-noise degeneracy**: two deterministic processor runs measure exactly 0, so the threshold collapses to the margin. Mitigation: the margin is pinned at 5e-4 with an independent justification; the CPU-versus-lavapipe fallback is recorded if the margin-only threshold is judged too loose.
*   **Long-context infeasibility**: a 131,072-token prompt-processing run with all 11.7 GiB of routed experts on the processor could take hours. Mitigation: the speed probe extrapolates before the run is committed; the check-5 pass rule is conditional (the 131k prompt is required only if feasible).
*   **NVIDIA-only measurement**: Medion measures the NVIDIA driver; the RADV side cannot be measured here. Mitigation: the driver-margin note states this limit explicitly and keeps a margin for RADV's overhead, reasoned from rdna2/memplan.md:63-66.
*   **False-pass risks**: the gate must fail loudly while the threshold is unset, must parse the KL statistics block (the tool exits 0 on failure), must require a nonzero node count for the split check, and must match numeric answers as whole tokens (not substrings). Each is encoded in the check rules above.

--------------------------------------------------------------------------------

## Alternatives Considered

### Alternative A: build provisioning: rebuild on Medion (chosen) versus push the milestone-1 closure tar versus hybrid overlay

*   **Pros (chosen)**: certifies the shipped code; proven (E11, and the rebuild that already ran: run 20261209-183253-dfeb, EXIT 0, ~5 minutes); dependencies substituted from the allowed cache.nixos.org.
*   **Cons**: the closure tar does not survive box recreation (`/job` is box-specific), so it is provisioned into /cache (shared, survives recreation).
*   **Rejected: milestone-1 closure tar**: functionally sufficient for the checks (the later fork changes are tests-only and environment-gated prints) but certifies the wrong build; reaching the box requires an unverified path because harness/store is gitignored.
*   **Rejected: hybrid overlay**: impossible in Nix without a binary cache.

### Alternative B: gate shape: thin x570 driver plus in-box body, phase-split (chosen) versus one monolithic in-box run versus one medion call per check

*   **Rejected: monolith**: loses all nine verdicts on one failure; partial reruns impossible.
*   **Rejected: per-check calls**: pay box wake and repository-sync overhead nine times; risk the 30-idle-minute expiry between calls.
*   **Chosen**: matches the repository's convention (gates run on x570; harness/fetch-model.sh runs in the box yet lives in harness/); keeps run-all.sh's contract intact; confines the multi-hour work to one detached run.

### Alternative C: prompt serving: one llama-server load reused across checks (chosen) versus llama-cli per prompt versus hybrid

*   **Rejected: llama-cli per prompt**: multiplies a 15.5 GB load by 14 and multiplies the ways the gate fails for infrastructure reasons. (The command-line interface spawns an in-process server, so it would work, but each invocation reloads.)
*   **Chosen**: the server serves text, images, long context and the MTP comparison from one load; the split-check and the MTP run get their own sequential runs because the flags differ.

### Alternative D: self-noise definition: CPU-versus-CPU as written with the margin pinned independently (chosen) versus redefine as CPU-versus-lavapipe

*   **Chosen**: the written procedure measures 0 exactly (deterministic runs), which is itself recorded; the threshold rests on a margin of 5e-4 justified from the correctness gate's tolerance budget.
*   **Fallback kept**: CPU-versus-lavapipe measures real nondeterminism but deviates from thresholds.md:16-18 and needs an EVIDENCE entry.

### Alternative E: long-context check: KA-10/KA-11 as frozen plus proof the 131,072 caches allocate (chosen) versus add a 131,072-token buried-fact prompt versus reinterpret the frozen length

*   **Rejected: reinterpret**: never a silent downgrade.
*   **Conditional: add the 131k prompt**: allowed (stricter-only, with an EVIDENCE entry) and the honest reading of MISSION.md:166 plus :218, but a 131k-token prompt-processing run with all 11.7 GiB of routed experts on the processor could take hours; the check-5 pass rule requires it only if the speed probe shows it feasible.

### Alternative F: MTP tool: llama-server (chosen) versus llama-cli versus examples/speculative-simple

*   **Chosen**: the server prints the per-request `draft acceptance =` line at info level (server-context.cpp:832-834) and serves every prompt from one load. (The command-line interface also runs speculation: it spawns an in-process server through the llama_server library symbol, so the same info-level line appears; the server is still chosen because it serves all prompts from a single load instead of one prompt per invocation.)
*   **Rejected: speculative-simple**: an example, not the shipped path; the gate should test what ships.

### Alternative G: split-check placement: text-only prompt so the projector never enters the graph (chosen) versus whitelist projector-on-processor in image runs

*   **Chosen**: dissolves the ambiguity MISSION.md:159's exception list leaves open (the projector is not in the exception list).
*   **Fallback kept**: whitelist projector-on-processor as by-design for any future image-run split check, with the reading recorded in EVIDENCE.md.

### Alternative H: card-memory pass line: model-attributable usage against the 7.0 GiB budget (chosen) versus raw whole-card usage versus 5.00 GiB as the hard fail

*   **Rejected: raw whole-card usage**: includes desktop, driver and foreign processes; on a display-driving card it false-fails a passing model.
*   **Rejected: 5.00 GiB hard fail**: it excludes compute buffers, so a hard fail there false-fails; the logger's total includes compute buffers and staging, so it cannot be compared to 5.00 GiB either.
*   **Chosen**: gate on the model-attributable delta (whole-card delta minus foreign processes) against the 7.0 GiB budget, with the logger device total and the 5.00 GiB cross-check both recorded.

### Alternative I: reference-logits cache key: build identity plus text hash plus n_ctx plus n_vocab (chosen) versus filename only

*   **Rejected: filename only**: the runtime format checks (perplexity.cpp:1699-1714) catch mismatches only at run time; if the fork changes between reference computation and card run, cached logits are stale.
*   **Chosen**: a committed key file in /cache/m4/ prevents silent staleness.

### Alternative J: speculative decoding on by default (owner directive) versus MTP as a separate check run only

*   **Chosen (owner, 2026-12-09)**: the shipping configuration carries `--spec-type draft-mtp`; the rehearsal measures the shipping configuration's load and card memory, and the plain run is the comparison baseline.
*   **Rejected: MTP check only**: would certify a configuration that does not ship; the owner wants speculation on.

--------------------------------------------------------------------------------

## Non-Functional Requirements

*   **Hard rules honoured**: no ROCm or HIP anywhere (the closure's paths contain none); no Python (bash plus node TypeScript, type-checked with tsc-rs); no sudo; the model never loads outside Medion boxes; nothing model-sized or logits-sized lands on x570; every RX 6600 speed number stays "projected"; a run without the box memory cap recorded, or with the model in more card memory than the plan says, must not happen.
*   **Performance**: the whole gate (probes plus the detached run) is bounded by the model loads and the perplexity runs; the speed probe extrapolates before the long runs are committed. The image fallback (per-image llama-cli) adds two loads. No load-testing of the machine outside the gate.
*   **Rollback**: the gate is additive (new scripts, new frozen files); reverting means deleting them. The threshold and allowlist freeze once and may only be made stricter.
*   **Evidence discipline**: rdna2/gate-runs/ logs stay local and gitignored per the existing convention; EVIDENCE.md entries copy decisive lines verbatim; the E10 contradiction (AMD page cited while STATE.md:46 says AMD pages are unreachable) gets a correction note pointing at E21/TechPowerUp.

## Additional Resources

*   MISSION.md (milestone 4 at :213-224, gate table at :152-160, hard rules at :46-64)
*   rdna2/STATE.md, rdna2/memplan.md, rdna2/EVIDENCE.md (E1-E21)
*   harness/thresholds.md, harness/known-answers/prompts.tsv, harness/run-all.sh, harness/gates/*.sh
*   concepts_brief.md (six brainstorm passes, 2026-12-09)
*   Pinned fork source: common/arg.cpp, common/speculative.cpp, common/log.cpp, common/common.cpp, tools/perplexity/perplexity.cpp, tools/cli/cli-context.cpp, tools/server/server-context.cpp, ggml/src/ggml-backend.cpp, ggml/src/ggml-vulkan/ggml-vulkan.cpp, src/llama-model-loader.cpp, src/models/qwen4exp.cpp, vendor/stb/stb_image.h, tools/mtmd/mtmd-helper.cpp

## Future Improvements

*   **The idea**: a 131,072-token buried-fact prompt as a stricter addition to the known-answer set, if the speed probe shows prompt processing is feasible.
*   **The idea**: the CPU-versus-lavapipe self-noise measurement, if the margin-only threshold is judged too loose once measured.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

### Target Files to Create/Modify

#### 1. `harness/gates/rehearsal.sh` (Modify: replaces the milestone-0 stub)

*   **Type / Scope**: bash gate driver, runs on x570.
*   **Proposed Changes**: check the frozen threshold is set in harness/thresholds.md (else FAIL loudly); launch one detached medion GPU run of the body script (`medion --gpu --pod m4 --image nixos/nix --detach sh -c '...'`); poll /job/runs/<id>.log for `EXIT <code>` with a bounded poll (poll-timeout is a clear FAIL); pull the artifacts with `medion pull /job/src/m4-artifacts --to rdna2/gate-runs/<stamp>/ --pod m4`; apply the pass criteria (known answers matched, KL under threshold, split allowlist, MTP text identical, card memory under budget, loads ready); print one verdict line; exit 0/1. House conventions: `set -u`, the ROOT/RUNDIR pattern, marker-grep verdicts (harness/gates/correctness.sh:47-67).

#### 2. `harness/rehearsal-body.sh` (Create)

*   **Type / Scope**: bash script that runs inside the Medion box (synced with the repo, like harness/fetch-model.sh).
*   **Proposed Changes**: idempotent closure extraction (tar from /cache/vulkan-store, rebuild fallback via harness/build-vulkan.nix); a startup check that llama-server is present, and the three model files verified by harness/fetch-model.sh (idempotent, SHA-256 verified, re-downloads on mismatch: fetch-model.sh:14-27) rather than a bare stat; phase 1 (run C: card perplexity against the cached base); phase 2 (llama-server plain run: load check, 14 known answers, images via the server image API, long context; then the MTP-on run: load check, card memory, system memory, KA plus code-prompt re-run, acceptance rate); phase 3 (split-check run on the MTP-on configuration with GGML_SCHED_DEBUG=2 and -lv 5 on a text-only prompt); nvidia-smi card-usage sampling (memory.used/memory.total plus compute-apps); cgroup cap reading (memory.max, memory.current, memory.peak); writes per-check logs and m4-answers.jsonl under /job/src/m4-artifacts/; exits with a fail flag. The shipping flags live in one block at the top, sourced by every run. The body greps the load log for the "lazy read enabled" line and for the mmap-unavailable warning, failing with the matching instruction.

#### 3. `harness/match-answers.ts` (Create)

*   **Type / Scope**: node TypeScript, runs on x570 (the driver pulls the raw answers and matches them).
*   **Proposed Changes**: implement prompts.tsv:24-25 literally (trim, case-insensitive; a numeric answer may carry surrounding text only if the number appears as a whole token, so expected `391` must not match `3910`: use token equality or a word-boundary match); read the pulled m4-answers.jsonl and prompts.tsv; print per-prompt pass/fail and the verdict; exit 0 iff all pass. Run `node harness/match-answers.ts` directly (the repository convention: harness/memplan.ts and harness/gen-known-answers.ts run the .ts under Node type stripping, MISSION.md:50-52); type-check with `tsc-rs --strict`. No emitted-JS step (the matcher runs once per gate, not in a loop).

#### 4. `harness/reference-text.txt` (Create)

*   **Type / Scope**: the fixed reference text for the KL runs, committed and frozen.
*   **Proposed Changes**: ~9,000-10,000 tokens of plain prose chosen once: the source floor is 2 × n_ctx tokens at the identical `-c 4096` (tools/perplexity/perplexity.cpp:478-483), so "a few thousand" would fail. Committed to the repository (no download, allowlist untouched); frozen with an EVIDENCE entry; its hash is part of the logits cache key. The speed probe only confirms wall-clock; it does not move the frozen length.

#### 5. `harness/allowed-cpu-ops.txt` (Create)

*   **Type / Scope**: the frozen split-check allowlist, tensor `node->name` plus the backend bracket, name-plus-reason, following the allowed-spills.txt precedent (real TAB between name and reason).
*   **Proposed Changes**: derived from the phase-3 MTP-on scheduler-debug output (so it contains the MTP-graph node names); covers routed-expert operations (regex `\.ffn_(up|down|gate|gate_up)_(ch|)exps`), token-embedding row lookups and n-gram table lookups; a processor-side node is one whose backend bracket lists CPU; re-derived only with an EVIDENCE entry.

#### 6. `harness/thresholds.md` (Modify)

*   **Type / Scope**: frozen numbers file.
*   **Proposed Changes**: this item owns the threshold freeze. After the pre-gate runs A and B (run ad hoc per the box skill, not a target-file script), the measured self-noise p99 (expected 0) plus the 5e-4 margin is recorded here. Replace the "NOT YET SET" divergence section with the measured threshold (5e-4), its derivation (self-noise p99 = 0, the margin 5e-4 and its justification from the correctness gate's tolerance budget), and the freeze date; record the draft acceptance rate in "Other frozen numbers"; change the process-system-memory budget line (thresholds.md:9) from 24 GiB to the owner's 20 GB (18.6 GiB, stricter-only, owner directive 2026-12-09, citing the owner directive date rather than MISSION.md, with an EVIDENCE entry noting MISSION.md:157/:292 keep 24 GiB); all changes may only be made stricter afterwards.

#### 7. `harness/memplan.ts` (Modify)

*   **Type / Scope**: node TypeScript memory calculator, type-checked with tsc-rs strict.
*   **Proposed Changes**: the system-memory budget constant (memplan.ts:531, `systemBudget = 24 * GiB`) changes to the owner's 20 GB (18.6 GiB, owner directive 2026-12-09, stricter-only); the markdown() generator's document output line (memplan.ts:639) reads "13.75 GiB upper bound of the 18.6 GiB budget — FITS"; the generated "divergence threshold is not set yet" line (memplan.ts:587-588) and the "What is not in this plan" speculative-decoding line (memplan.ts:657-658) are updated by the generator (the MTP addendum and the threshold status go inside the generator, not as a hand edit of the generated file, so regeneration does not wipe them); the memory-plan gate is re-run and must still PASS.

#### 8. `harness/gates/memory-plan.sh` (Modify)

*   **Type / Scope**: the memory-plan gate script.
*   **Proposed Changes**: the header comment (:12, "process system memory <= 24 GiB") and the PASS verdict (:64, "plan fits card 7.0 GiB and system 24 GiB") are updated to the tightened budget (18.6 GiB), so the gate's verdict does not misreport the budget after the memplan.ts change.

#### 9. `rdna2/EVIDENCE.md` (Modify)

*   **Type / Scope**: evidence log.
*   **Proposed Changes**: one entry per claim (the build run and closure inventory including llama-server, probe results, threshold derivation, gate run, MTP acceptance rate, card-memory numbers, cap discrepancy, driver-margin note), following the E19 granularity precedent; a correction note on E10 pointing at E21/TechPowerUp as the authoritative RX 6600 spec source; the new closure's path count and tar size measured, not carried from milestone 1.

#### 10. `rdna2/STATE.md` (Modify)

*   **Type / Scope**: state file, stays under 150 lines.
*   **Proposed Changes**: new milestone-4 section (nine checks compressed to per-check one-liners with evidence references); the divergence-threshold open problem resolved; the Next and Fixed-numbers sections updated (threshold frozen, acceptance rate recorded, the system-memory budget line changed from 24 GiB to the owner's 20 GB / 18.6 GiB so STATE.md:54 does not contradict thresholds.md:9).

#### 11. `rdna2/memplan.md` (regenerated, not hand-edited)

*   **Type / Scope**: the memory plan document, generated wholesale by the memory-plan gate (`node harness/memplan.ts --md rdna2/memplan.md`, memory-plan.sh:40).
*   **Proposed Changes**: regenerated with the tightened system budget (the system line reads "13.75 GiB upper bound of the 18.6 GiB budget — FITS"); the MTP addendum and the threshold status are produced by the memplan.ts markdown() generator (item 7), so a later regeneration (milestone 6 revisits expert placement and re-runs the gate) does not wipe them. No hand edit of this generated file.

#### 12. `harness/run-all.sh` (no change)

*   The single-gate mode (`harness/run-all.sh rehearsal`) already exists (run-all.sh:22-25); the evidence entry states that milestone 4's pass is this invocation, because the full run stops at the speed-projection stub.

#### 13. `docs/designs/milestone-4-rehearsal-gate.md` (Create), `concepts_brief.md` and `design_draft.md` (housekeeping)

*   The finalized design is saved to `docs/designs/milestone-4-rehearsal-gate.md` (the directory is created; no SITEMAP.md exists). The working copies concepts_brief.md and design_draft.md are removed from the repository root once the design is committed (no stranded work).

### Verification Plan

*   **Type check**: `tsc-rs --strict harness/match-answers.ts` clean before the gate runs; the .ts runs directly under Node (the repository convention).
*   **Gate self-test**: the driver fails loudly while the threshold is unset (run before the threshold is frozen); the body's closure extraction is idempotent (run twice).
*   **Probe acceptance**: P1, P2, P4, P5 and P7 each print a decisive line; P4 (tiny load) is the highest-information probe: load time, card totals against 5.00 GiB and 7.0 GiB, system memory against the cap, a minimal llama-perplexity invocation that settles the add-end-of-sequence assertion, and the first memory-logger output. Probes are run ad hoc from the box skill; their decisive lines go straight into EVIDENCE.md (no separate probe scripts in the target list). The split allowlist is fed by the phase-3 MTP-on scheduler-debug output, not by any probe.
*   **Pre-gate measurement (runs A and B)**: run ad hoc per the box skill before the gate, like the probes (no target-file script: they are two llama-perplexity invocations). Run A writes /cache/m4/ref.kld and its cache key file; run B prints the self-noise statistics block. Item 6 (thresholds.md) owns recording the frozen threshold (p99 + 5e-4) after B, with the EVIDENCE entry. The gate re-runs only run C.
*   **End-to-end**: `harness/run-all.sh rehearsal` exits 0 with all nine checks green; the logs under rdna2/gate-runs/ contain the decisive lines the EVIDENCE entries quote.
*   **Regression**: the known-answer set and frozen numbers are unchanged or stricter; the no-ROCm property of the closure is re-checked (no rocm/hip/hsa/amdgpu-pro path).

--------------------------------------------------------------------------------

*Drafted with the Elephant-Goldfish Model*