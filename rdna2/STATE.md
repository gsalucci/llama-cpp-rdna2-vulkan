# STATE — llama.cpp for RX 6600 over Vulkan

Update after every step. Keep under 150 lines. Read MISSION.md, this file, last 40 lines of EVIDENCE.md first, every session.

## Current milestone: 1 (correctness without any card) — IN PROGRESS

Milestone 0 COMPLETE 2026-12-09 (E1-E5): repo on branch `rdna2` at tag `b13083` (contains qwen4 `74e7f446`), mission files at root, harness stubs, known-answer set (14 prompts + 2 images), thresholds file; gate run-all.sh fails at no-ROCm with clear message (E5).

## Milestone 1 state (2026-12-09)
- Model files verified: x570 SHA-256 == HF API metadata, all 3 files (E6). x570 "00002" file == HF ngram-Q8_0.
- Download to Medion /cache/models: detached run `20261209-020202-c556` (box llama-cpp-rdna2-vulkan-497764216, nixos/nix). harness/fetch-model.sh re-verifies SHA-256 after download. EXIT code pending.
- Vulkan build on Medion: detached run `20261209-020532-bee4` (pod `build`, nixos/nix): `nix build .#vulkan` + `nix copy --to file:///job/vulkan-store`. Deps from cache.nixos.org. EXIT code pending.
- flake.lock committed (8e65fdf): nixpkgs c555305..., flake-parts 63bf28d... (E7).
- Build facts: `.#vulkan` = useVulkan=true, useRocm=false; GGML_NATIVE=false upstream (package.nix:252); tests+examples built (LLAMA_STANDALONE=ON), test-backend-ops installed (LLAMA_TESTS_INSTALL=ON).
- boxd hosts: medion (16 cpu, 1 GPU, container+vm, images=toolbox+nixos/nix usable via --image), xps9700 (memory-tight). All builds offload via medion/box (boxd).

## Next (milestone 1)
1. Wait for c556 + bee4; gate on EXIT codes; record in EVIDENCE.
2. Op extraction on Medion CPU backend: llama-cli GGML_SCHED_DEBUG=2, small context -> harness/qwen4-ops.txt (ops/types/shapes). Needs build done (CPU-only suffices; .#vulkan build includes CPU backend).
3. x570 container (nixos/nix, --memory 8g --cpus 8): nix copy closure from medion /job/vulkan-store, install mesa (lavapipe) + vulkan-tools from cache.nixos.org, run test-backend-ops -b Vulkan0 with GGML_VK_DISABLE_COOPMAT=1 GGML_VK_DISABLE_COOPMAT2=1 for the op list.
4. Implement harness/gates/correctness.sh; record evidence.

## Open problems / TODO
- Verify RX 6600 specs from AMD specification page, record source (before milestone 3/6).
- Divergence threshold: set at milestone 4 self-consistency measurement, freeze with evidence. Until set, gates using it fail.
- Do NOT copy model to Medion from x570; download from HF into /cache (in progress), verify SHA-256 (script does).
- Shallow fetch (depth 200) — deepen before history-dependent work.
- Medion /nix store is ephemeral (box recreation); closure copied to /job/vulkan-store by the build run for reuse.
- Fleet hands-off: qwen4-35b-strata, slot-proxy, llama-swap, lane containers, RTX 3060, RTX 2080 SUPER.

## Fixed numbers (frozen after M0; changes need EVIDENCE entry, stricter only)
- Context 131072; speed target 25 tok/s (projected); card budget 7.0 GiB; process system memory 24 GiB; known-answer set harness/known-answers/. See harness/thresholds.md.