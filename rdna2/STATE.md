# STATE — llama.cpp for RX 6600 over Vulkan

Update after every step. Keep under 150 lines. Read MISSION.md, this file, last 40 lines of EVIDENCE.md first, every session.

## Current milestone: 1 (correctness without any card) — IN PROGRESS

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

## Next
1. Milestone 1 gate (correctness) PASSED on lavapipe — commit M1 progress (deterministic test seeding + MUL_MAT per-tensor-RNG decoupling fix + correctness.sh gate + EVIDENCE E13-E15 + this state + harness/fetch-model.sh).
2. Milestone 2 (RDNA 2 compile gate): drm-shim Mesa build on Medion, navi21 profile (harness/navi21-profile.json), pipeline stats (harness/rdna2-pipelines.tsv). Note milestone 1's caveat: lavapipe subgroup size differs from RDNA 2.
3. (Later gates, not milestone 1: rehearsal gate runs the real IQ3_XXS on a Medion box / RTX 2080 against harness/known-answers.)

## Open problems / TODO
- Verify RX 6600 specs from AMD specification page, record source (before milestone 3/6).
- Divergence threshold: set at milestone 4 self-consistency measurement, freeze with evidence. Until set, gates using it fail.
- Do NOT copy model to Medion from x570; download from HF into /cache (in progress), verify SHA-256 (script does).
- Shallow fetch (depth 200) — deepen before history-dependent work.
- Medion /nix store is ephemeral (box recreation); closure copied to /job/vulkan-store by the build run for reuse.
- Fleet hands-off: qwen4-35b-strata, slot-proxy, llama-swap, lane containers, RTX 3060, RTX 2080 SUPER.

## Fixed numbers (frozen after M0; changes need EVIDENCE entry, stricter only)
- Context 131072; speed target 25 tok/s (projected); card budget 7.0 GiB; process system memory 24 GiB; known-answer set harness/known-answers/. See harness/thresholds.md.