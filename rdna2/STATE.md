# STATE — llama.cpp for RX 6600 over Vulkan

Update after every step. Keep under 150 lines. Read MISSION.md, this file, last 40 lines of EVIDENCE.md first, every session.

## Current milestone: 2 (RDNA 2 compile gate) — COMPLETE 2026-12-09 (gate PASS on drm-shim navi21, 79 pipelines, E16-E19). Next: milestone 3 (memory plan gate).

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

## Next
1. Milestone 3 (memory plan gate, MISSION.md:197-212): harness/memplan.ts (node, no dependencies) reads GGUF headers and computes card/system memory for a build, context length, batch sizes and offload split; self-test with hand-computed numbers; chooses the attention cache type (f16 or q8_0) and how many expert layers stay on the card; gate output rdna2/memplan.md. Build choice needs the milestone 6 projection; start with IQ3_XXS.
2. Milestone 4 (rehearsal on Medion): run the real IQ3_XXS against harness/known-answers.

## Open problems / TODO
- Verify RX 6600 specs from AMD specification page, record source (before milestone 3/6).
- Divergence threshold: set at milestone 4 self-consistency measurement, freeze with evidence. Until set, gates using it fail.
- Do NOT copy model to Medion from x570; download from HF into /cache (in progress), verify SHA-256 (script does).
- Shallow fetch (depth 200) — deepen before history-dependent work.
- Medion /nix store is ephemeral (box recreation); closure copied to /job/vulkan-store by the build run for reuse.
- Fleet hands-off: qwen4-35b-strata, slot-proxy, llama-swap, lane containers, RTX 3060, RTX 2080 SUPER.

## Fixed numbers (frozen after M0; changes need EVIDENCE entry, stricter only)
- Context 131072; speed target 25 tok/s (projected); card budget 7.0 GiB; process system memory 24 GiB; known-answer set harness/known-answers/. See harness/thresholds.md.