# STATE — llama.cpp for RX 6600 over Vulkan

Update after every step. Keep under 150 lines. Read MISSION.md, this file, last 40 lines of EVIDENCE.md first, every session.

## Current milestone: 5 (baseline) — COMPLETE 2026-12-10 (tag baseline-b13083; Medion prompt 183.48 tok/s, generation 5.53 tok/s with MTP on, E30). Next: milestone 6 (optimization loop; dispatches-per-token is the main speed lever).

Milestone 0 COMPLETE 2026-12-09 (E1-E5): repo on branch `rdna2` at tag `b13083` (contains qwen4 `74e7f446`), mission files at root, harness stubs, known-answer set (14 prompts + 2 images), thresholds file; gate run-all.sh fails at no-ROCm with clear message (E5).

## Milestone 1 state (2026-12-09)
- Model files verified: x570 SHA-256 == HF API metadata, all 3 files (E6). x570 "00002" file == HF ngram-Q8_0.
- Model in Medion /cache/models (E9, download verified, EXIT 0).
- Vulkan build on Medion done (E11): `.#vulkan`-style build via harness/build-vulkan.nix (useVulkan=true, useRocm=false, useWebUi=false), run 20261209-021357-2681 EXIT 0; closure (9 paths, 28M NAR / 150M tar) copied to /job/vulkan-store and pulled to x570 harness/store/paths.tar.
- Fork fix committed (312650b): webui no longer forced into build graph (E11).
- Op list exported on Medion CPU backend (E12): harness/qwen4-ops.txt, 272 test objects, 32 unique ops, c=512, pp+tg.
- x570 gate container `rdna2-gate` (nixos/nix, --memory 8g --cpus 8, repo mounted /src): closure extracted to /nix/store, testdeps (mesa 26.3.1 + vulkan-tools, pinned flake nixpkgs) built from cache.nixos.org; lavapipe ICD = result/share/vulkan/icd.d/lvp_icd.x86_64.json; vulkaninfo sees llvmpipe (warp 8, int dot 0, coopmat m1).
- KEY FINDING: llvmpipe reports PHYSICAL_DEVICE_TYPE_CPU; ggml-vulkan default filter keeps only Discrete/Integrated GPU → "No devices found". Fix: GGML_VK_VISIBLE_DEVICES=0 (bypasses the type filter). Warning "Device type is CPU" is expected.
- Correctness gate PASS (harness/gates/correctness.sh, log rdna2/gate-runs/correctness.log): test-backend-ops -b Vulkan0 --test-file qwen4-ops.txt, GGML_VK_VISIBLE_DEVICES=0, GGML_VK_DISABLE_COOPMAT=1 GGML_VK_DISABLE_COOPMAT2=1, GGML_TEST_SEED=1234. tolerated=7 unexplained=0. The 7 tolerated are test_generic_op artifacts (SQRT NaN, TOP_K order, GATED_DELTA_NET f32 overflow, LIGHTNING_INDEXER f16 tolerance) explained in E15; built-in per-op tests pass (E14).
- Fork change — deterministic test seeding (tests/test-backend-ops.cpp): GGML_TEST_SEED env makes init_tensor_uniform reproducible (unset = upstream random_device). Gate default seed 1234.
- Fork change — MUL_MAT large-k fix (E13): the fixed seed made every tensor draw the SAME RNG sequences, correlating quantized-weight (src0) and activation (src1) inputs; that correlated pattern pushed Vulkan-vs-CPU MUL_MAT past 5e-4 at large k (q8_0 k=8192 ERR 0.100, q?_K k=4096 ERR ~0.002). NOT an accumulation bug (f32 acc confirmed, f32-vs-f64 NMSE < 1e-9 over k=8192) and NOT shape-driven (random_device inputs pass). Fix: per-tensor RNG decoupling in init_tensor_uniform (counter x golden-ratio offset). Control: same seed 1234, correlated build FAILS, decoupled build PASSES; robust across seeds. The 5 Qwen4 graph shapes (node_12, linear_attn_out-{0,1,2,8}) added as built-in test_mul_mat cases and pass.
- Closure rebuilt: /nix/store/6xz9f4a4mzlmg1ji3s5k8rigyrpdl9s2-llama-cpp-vulkan-0.0.0 (harness/store/ gitignored; closure-path.txt + paths.tar local, extracted into rdna2-gate).

## Milestone 2 state (2026-12-09)
- Mesa 26.3.1 with the amdgpu drm-shim built on Medion (harness/build-m2.nix; overrideDerivation appends -Dtools=drm-shim because nixpkgs' mesa derivation does not expose the meson tools option). Path in harness/store/m2-path.txt; transferred into rdna2-gate via harness/store tars (E16).
- Shim device: "AMD Radeon RX 6800 (RADV NAVI21)", DISCRETE_GPU, Vulkan 1.4.363, warp size 32 (the fork's RDNA 2 specialization, get_subgroup_size), int dot 1, matrix cores none, 16384 MB. Profile: harness/navi21-profile.json. navi21 (gfx1030) is the sanctioned stand-in for the RX 6600 (navi23/gfx1032) — same RDNA 2 instruction set (E16).
- Fork instrumentation (E17, ggml-vulkan.cpp +14/-1): GGML_VK_PIPELINE_STATS="*" prints stats for every pipeline; the same env var makes the backend print the detected architecture. Closure /nix/store/f84d879gzf5aphfyks2r76p83cp7z890-llama-cpp-vulkan-0.0.0 (harness/store/closure-path.txt).
- Compile gate PASS (harness/gates/rdna2-compile.sh; verdict rdna2/gate-runs/rdna2-compile-gate.out): AMD_RDNA2 detected, 79 pipelines created without error. Accounting: 267 ran + 2 unsupported (GET_ROWS q8_0, 12.5 GiB source, exceeds the device limit on both devices) + 3 empty-tensor allocation failures (CPY cases at file lines 158/162/166; zero-size buffers rejected by the shim; pipelines covered by sibling non-empty cases) (E19).
- The gate runs PERF mode: test mode segfaults under the shim — the shim drops the staging copies, so the CPU comparison backend reads garbage expert ids in the row-map MUL_MAT_ID cases (E18). Numeric correctness is the lavapipe correctness gate's job.
- Spills: only soft_max_f32 (Spilled SGPRs 98, Scratch size 0 — no scratch memory allocated), listed in harness/allowed-spills.txt with the reason; the other 78 pipelines have zero spills. Stats: harness/rdna2-pipelines.tsv.
- Correctness regression on the new closure: tolerated=7 unexplained=0, identical to M1 (rdna2/gate-runs/correctness-gate.out; M1 log preserved as correctness-m1.log).
- Device-limit difference (E16): lavapipe maxStorageBufferRange 128 MiB vs shim ~4 GiB, so the 318 MiB MUL_MAT q6_K and 970 MiB GET_ROWS bf16 cases run only on the shim.

## Milestone 3 state (2026-12-09)
- harness/memplan.ts: GGUF header parser (KV-first layout per gguf.cpp) + memory model mirroring the fork's code, every formula cited to a source line (E20). Runs `node harness/memplan.ts` (Node 24 type stripping, like gen-known-answers.ts); type-checked clean with tsc-rs strict.
- Self-test on every run: synthetic hand-computed case, ggml row sizes, and the MISSION.md estimate against the real header — f16 25,600 B/token -> 3,355,443,200 B (3.36 GB), q8_0 keys+values with f16 indexer 16,000 B/token -> 2,097,152,000 B (2.10 GB). Both match MISSION.md exactly.
- Parsed model facts: 41 blocks (40 trunk + 1 MTP), 10 attention (3,7,...,39) + 30 recurrent; headK/V 256, headKv 2; indexer head 128, compress ratio 4; ssm conv 4 / inner 4096 / state 128 / group 16; ple layer [1], ngram 3, heads 8, conv 4; hc 4; embd 2048. Shard 1 tensors 14.46 GiB; PLE table 160,003,584 rows x 136 B = 20.27 GiB; mmproj 861 MiB.
- Cache: f16 keys+values+indexer = 25,600 B/token -> 3.13 GiB at 131,072; recurrent state 63.1 MiB (f32, fixed by code). q8_0 not chosen: divergence threshold unset (milestone 4).
- Plan: -ngl 42 -cmoe --no-mmproj-offload -c 131072. Card 5.00 GiB (weights 1.81 + caches 3.19) of 7.0 GiB; system upper bound 13.75 GiB of 24 GiB. Alternative -ngl 16 (experts on card) 6.78 GiB card — milestone 6 projection revisits expert placement.
- Compute buffers deliberately NOT guessed (MISSION.md:200-201): measured in milestone 5 from llama.cpp's own logs; 2.0 GiB card headroom reserved. PLE residency 272 MiB is a labeled upper-bound estimate (prefetch is row-level, table stays mmap'd — qwen4exp.cpp:1376-1383); milestone 5 measures real pages.
- Gate: harness/gates/memory-plan.sh PASS (rdna2/gate-runs/memory-plan.log); document rdna2/memplan.md generated by the gate. Cross-check against llama.cpp's KV/RS/model buffer-size logs happens in the milestone 4 rehearsal (models run only on Medion).

## Milestone 4 state (2026-12-10)
- Rehearsal gate PASS (run 6: stamp 20261210T020446Z, box run 20261210-030447-25bd, exit 0; E26). Card delta 6368 MiB of 7168 (peak 6369, baseline 1); device peaks plain 5458 / MTP 6236 MiB; driver overhead ~133 MiB (E25's ~149 consistent); MTP adds 778 MiB device over plain (plan's 320 MiB estimate low, measured recorded). Anon peaks 3761 / 4124 MiB of 19073; cap 27 GiB (owner-raised, E24); oom_kill no rise. 14/14 known answers both runs; MTP text byte-identical; p99 KLD 0.000000 < 5.0e-4 (frozen, E22); 2406 SPLIT lines, 194 processor-side nodes all in harness/allowed-cpu-ops.txt; acceptance 0.7517 token-weighted (548/729, 14 requests, deterministic — frozen in thresholds.md).
- --image-min-tokens 1024 in the shipping flags (E27): stable grounding for the 640x200 BMPs (~1044 tokens over the 1024 minimum); run 4's KA-12 near-tie fixed, exact in runs 5 and 6; affects image tokenization only, cache key unchanged.
- Gate fixes (E28/E29): check 8 by sha256sum (box lacks diff/cmp/awk/sed); body.log checked non-empty not existing; anon.peak read from the per-sample debug file (run 5's plain 0 was a lost write) + gate fails on empty/zero anon; matcher self-test runs inside the gate before check 3.
- Deliverables: harness/gates/rehearsal.sh (exit 0 on pass), harness/rehearsal-body.sh, harness/match-answers.ts, harness/allowed-cpu-ops.txt, harness/threshold-runs.sh, harness/split-probe.sh, harness/reference-text.txt (42,513 B, hash E22); threshold frozen 5.0e-4 in harness/thresholds.md.

## Milestone 5 state (2026-12-10)
- Baseline committed and tagged `baseline-b13083` (fork at 759750e; the fork's backend changes above upstream b13083 are non-behavioral — ggml-vulkan.cpp instrumentation and test determinism only — so the fork's inference equals upstream; E30). Every gate green on this commit: no-ROCm, lavapipe correctness (tolerated=7 unexplained=0), RDNA 2 compile (79 pipelines, harness/rdna2-pipelines.tsv), memory plan, rehearsal (E26).
- Medion speeds (RTX 2080, Medion numbers, NOT RX 6600; harness/speed-baseline.sh, shipping config = plan flags + --spec-type draft-mtp, 4122-token prompt, temperature 0, seed 1234): prompt 183.48 tok/s (22465.51 ms), generation 5.53 tok/s (128 tokens, 22980.01 ms). MTP acceptance 0.62121 (82/132), mean length 2.82. A 3289-token sizing run cross-checks: 175.75 / 5.21 tok/s, acceptance 0.69106.
- Generation bottleneck (milestone 6's lever): -cmoe puts experts on the processor, so generation is bound by system memory bandwidth and many small dispatches per token, not card bandwidth (RTX 2080 has 448 GB/s vs RX 6600's 224 GB/s yet is slower). Run 6's plain ~5.0 vs MTP ~5.6 tok/s → MTP is a modest net gain, ships on.

## Next
1. Milestone 6 (optimization loop, MISSION.md:231-263): dispatches-per-token is the main speed lever (GGML_VK_PERF_LOGGER); build harness/project.ts (node, no dependencies, self-test) projecting >= 25 tok/s on the RX 6600 (card efficiency 0.70, DDR4-3200 51.2 GB/s); cost per dispatch from a cited source, never lower than Medion-measured; one hypothesis per commit, all gates green, measured effect or revert; every RX 6600 speed number says "projected".
2. Milestone 7 (flake): packages.default useVulkan=true useRocm=false GGML_NATIVE=false; wrapped binaries with VK_DRIVER_FILES at the flake's radeon_icd; apps.default with the plan flags; apps.doctor; hermetic checks (no-ROCm, correctness, RDNA2 compile).
3. Milestone 8: rdna2/REPORT.md.

## Open problems / TODO
- RESOLVED 2026-12-09: RX 6600 specs verified against TechPowerUp (https://www.techpowerup.com/gpu-specs/radeon-rx-6600.c3696, read with the Camoufox browser; E21). AMD's own pages stay unreachable from this network. All MISSION.md:142 figures confirmed: 28 compute units, 8 GB GDDR6 128-bit, 224.0 GB/s, 32 MB Infinity Cache, PCIe 4.0 x8. Instruction-set claims rest on the RDNA 2 ISA and device queries (E16/E17), not the page.
- RESOLVED 2026-12-10: divergence threshold frozen at 5.0e-4 (E22; derivation and margin justification there; harness/thresholds.md:15). Run 6 measured p99 KLD 0.000000 under it (E26).
- Do NOT copy model to Medion from x570; download from HF into /cache (in progress), verify SHA-256 (script does).
- Shallow fetch (depth 200) — deepen before history-dependent work.
- Medion /nix store is ephemeral (box recreation); closure copied to /job/vulkan-store by the build run for reuse.
- Fleet hands-off: qwen4-35b-strata, slot-proxy, llama-swap, lane containers, RTX 3060, RTX 2080 SUPER.

## Fixed numbers (frozen after M0; changes need EVIDENCE entry, stricter only)
- Context 131072; speed target 25 tok/s (projected); card budget 7.0 GiB; process system memory 18.6 GiB (20 GB decimal, owner directive 2026-12-09, tightening MISSION.md's 24 GiB, noted in EVIDENCE.md); known-answer set harness/known-answers/. See harness/thresholds.md.