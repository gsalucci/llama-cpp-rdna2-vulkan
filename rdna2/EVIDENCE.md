# EVIDENCE — every claim, with command, place, decisive output

Format: date, command, where it ran, decisive lines copied verbatim. A claim without an entry here is false.

## E1 — 2026-12-09 — x570 — upstream tags exist; b13083 present
Command: `git ls-remote --tags https://github.com/ggml-org/llama.cpp | grep -E 'b1308[0-9]'` and highest-b-number sort.
Output (decisive lines):
```
553923ee5c23e89fcb91efe21be851d75e4bb08f	refs/tags/b13081
5c28615b8266246ce5859320fad5ca622682e4aa	refs/tags/b13082
866dc60a3b378e4e40460cddd2fd59deb2e79205	refs/tags/b13083
307ffd87481d64aea413003ac9e798669f06d4ce	refs/tags/b13084
aa16847d7c49c1094d076dc8e1cdd2413b485a98	refs/tags/b13085
```
Highest b-tag at fetch time: b13085. Pinned: **b13083** (named by MISSION.md as latest on 2026-12-08; contains the qwen4 merge, verified E2).

## E2 — 2026-12-09 — x570 — pinned tag contains qwen4 commit 74e7f446
Command: `git fetch --depth 200 upstream refs/tags/b13083:refs/tags/b13083 && git merge-base --is-ancestor 74e7f446 b13083 && git log --oneline -1 74e7f446`
Output:
```
74e7f446 IS ancestor of b13083
866dc60 ggml-alloc: reuse view parents in place (#34030)     <- b13083
74e7f44 model: qwen4 (#33626)                                 <- 74e7f446
```
Fetch was shallow (depth 200). Deepen before history-dependent work.

## E3 — 2026-12-09 — x570 — branch rdna2 created from tag; mission files at root
Command: `git checkout -b rdna2 b13083` (after moving local MISSION.md/AGENTS.md aside; upstream tree contains its own AGENTS.md at root).
Output: `Si è passati a un nuovo branch 'rdna2'` / branch = rdna2. Tree files present: `src/models/qwen4exp.cpp`, `flake.nix`, `.devops/nix/package.nix`, `tests/test-backend-ops.cpp`.
Note: upstream AGENTS.md (blob at b13083:AGENTS.md) replaced by mission AGENTS.md at root; recover upstream copy any time via `git show b13083:AGENTS.md`.

## E4 — 2026-12-09 — x570 — mission facts re-checked against pinned source
Commands (greps at repo root on branch rdna2):
```
grep -oE 'GGML_OP_(GATED_DELTA_NET|SSM_CONV|LIGHTNING_INDEXER|TOP_K|DSV4_HC_[A-Z_]*)' ggml/src/ggml-vulkan/ggml-vulkan.cpp | sort -u
grep -rc <each GGML_VK_* var> ggml/src/ggml-vulkan/ggml-vulkan.cpp common/
grep -c 'AMD_RDNA2' ggml/src/ggml-vulkan/ggml-vulkan.cpp
grep -nE 'useVulkan|useRocm' flake.nix .devops/nix/package.nix
grep -c 'n-cpu-moe' common/arg.cpp ; grep -c '"--ple"' common/arg.cpp
grep -oE 'qwen4exp|QWEN4' src/models/qwen4exp.cpp | sort | uniq -c
```
Output (decisive):
```
GGML_OP_DSV4_HC_COMB / GGML_OP_DSV4_HC_POST / GGML_OP_DSV4_HC_PRE / GGML_OP_GATED_DELTA_NET / GGML_OP_LIGHTNING_INDEXER / GGML_OP_SSM_CONV / GGML_OP_TOP_K   (all present in vk support)
GGML_VK_PIPELINE_STATS: 3 | GGML_VK_DISABLE_COOPMAT: 8 | GGML_VK_DISABLE_COOPMAT2: 4 | GGML_VK_DISABLE_INTEGER_DOT_PRODUCT: 2 | GGML_VK_FORCE_MMVQ: 1 | GGML_VK_DISABLE_MMVQ: 1 | GGML_VK_PERF_LOGGER: 5 | GGML_VK_MEMORY_LOGGER: 1 | GGML_OP_OFFLOAD_MIN_BATCH: 1
AMD_RDNA2: 3 hits
flake.nix:154: vulkan = config.packages.default.override { useVulkan = true; };
package.nix: useRocm (l.43, default config.rocmSupport), useVulkan (l.45, default false); GGML_HIP/GGML_VULKAN cmake flags l.255-257
n-cpu-moe: 3 hits; --ple: 1 hit
qwen4exp: 48 hits
```
Caveat carried forward: a case label is not proof — some cases refuse types/shapes (milestone 1 must test real shapes on lavapipe).

## E5 — 2026-12-09 — x570 — M0 gate: run-all.sh fails at no-ROCm gate with clear message
Command: `bash harness/run-all.sh` (repo root, branch rdna2).
Exit code: 1. Output:
```
== GATE no-rocm ==
  FAIL (exit 1) — /home/moze/Sources/llama-cpp-rdna2-vulkan/rdna2/gate-runs/20261209T005706Z/no-rocm.log
  ---- last lines of .../no-rocm.log ----
no-ROCm gate: NOT IMPLEMENTED (milestone 7). Flake closure not inspectable yet.
Required check: nix path-info -r on packages.default closure | grep -Ei 'rocm|hip|hsa|amdgpu-pro' must be empty.
RUN FAILED at first failing gate; logs in /home/moze/Sources/llama-cpp-rdna2-vulkan/rdna2/gate-runs/20261209T005706Z
```
Also verified: `node harness/gen-known-answers.ts` writes both BMPs (640x200x24 per `file`) and both long prompts; ASCII dump of heron-7421.bmp shows legible "HERON 7421" centered (ink bbox x 202-433, y 86-113), otter-3094.bmp shows "OTTER 3094" (bbox x 202-437, y 86-113).
MILESTONE 0 COMPLETE.