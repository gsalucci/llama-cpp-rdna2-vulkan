# STATE — llama.cpp for RX 6600 over Vulkan

Update after every step. Keep under 150 lines. Read MISSION.md, this file, last 40 lines of EVIDENCE.md first, every session.

## Current milestone: 1 (correctness without any card) — NOT STARTED

Milestone 0 COMPLETE (gate run recorded in EVIDENCE.md E5, 2026-12-09).

## Done
- [x] Repo: `git init`, remote `upstream` = https://github.com/ggml-org/llama.cpp, branch `rdna2` from tag `b13083`.
- [x] Pinned tag verified: `b13083` = `866dc60a3b378e4e40460cddd2fd59deb2e79205`; qwen4 commit `74e7f446` ("model: qwen4 (#33626)") is an ancestor (git merge-base --is-ancestor). Evidence E2.
- [x] Upstream AGENTS.md replaced by mission AGENTS.md at root (upstream copy noted in E3 for recovery). MISSION.md added at root. `.synapse/` gitignored.
- [x] Facts re-checked against pinned source (E4): ops GATED_DELTA_NET/SSM_CONV/LIGHTNING_INDEXER/TOP_K/DSV4_HC_* in `ggml_backend_vk_device_supports_op`; env vars GGML_VK_PIPELINE_STATS, GGML_VK_DISABLE_COOPMAT(2), GGML_VK_DISABLE_INTEGER_DOT_PRODUCT, GGML_VK_FORCE_MMVQ, GGML_VK_DISABLE_MMVQ, GGML_VK_PERF_LOGGER, GGML_VK_MEMORY_LOGGER, GGML_OP_OFFLOAD_MIN_BATCH all present; `AMD_RDNA2` detection present; flake has `useVulkan` (flake.nix:154) and package.nix has `useRocm`/`useVulkan` options (lines 34-45, 255-257); `--n-cpu-moe` and `--ple` flags exist.
- [x] `harness/run-all.sh` + 7 gate stubs (fail by design), known-answer set, thresholds file written.
- [x] M0 gate: `harness/run-all.sh` runs and fails at no-ROCm gate with clear message (E5, exit 1). Known-answer artifacts generated and visually verified (E5).

## Next
1. Milestone 1: build nix container (nixos/nix on x570, `--memory 8g --cpus 8`), pinned llama.cpp + lavapipe + vulkan-tools; extract op list on Medion (CPU backend, GGML_SCHED_DEBUG=2 or C++ graph walk) → `harness/qwen4-ops.txt`; run test-backend-ops on lavapipe with COOPMAT disabled.
2. Read `~/.claude/skills/medion-build/SKILL.md` + `~/.claude/skills/box/SKILL.md` before first Medion call.
3. Commit M0 now (this commit), then start M1.

## Open problems / TODO
- Verify RX 6600 specs from AMD specification page and record source (needed before milestone 3/6; mission §2 lists: 28 CU, Navi 23/gfx1032, 8 GB GDDR6 128-bit 224 GB/s, 32 MB Infinity Cache, PCIe 4.0 x8, no cooperative matrix, integer dot product present).
- Divergence threshold numeric value: set at first Medion self-consistency measurement (milestone 4), freeze with evidence entry. Until set, gates using it fail.
- Model files on x570: `~/Sources/Strata-data-qwen4/gguf/` — read its README before milestone 4; do NOT copy to Medion, download from HF into /cache, verify SHA-256.
- Shallow fetch (depth 200) — deepen before any history-dependent work.

## Fixed numbers (frozen after M0; changes need EVIDENCE entry, stricter only)
- Context: 131072 tokens. Speed target: 25 tok/s (projected). Card budget: 7.0 GiB. Process system memory: 24 GiB. Known-answer set: harness/known-answers/. See harness/thresholds.md.