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

## E6 — 2026-12-09 — x570 — model file SHA-256: x570 copies == HF metadata
Command: `sha256sum` on ~/Sources/Strata-data-qwen4/gguf/ files; HF API `https://huggingface.co/api/models/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF?blobs=true`.
Output (all three match):
```
6c9edd5ee7913f23bb57160408b0f9c7acf9d92354b84dcaba7bdbc0a0e5b033  Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf (15537914144 B)
537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e  Qwen4-35B-A3B-UD-Q6_K_XL-00002-of-00002.gguf == ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf (21760487616 B)
93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a  mmproj-Qwen4-35B-A3B-BF16.gguf (902822048 B)
```
Note: the x570 "00002" file is the Q8_0 n-gram table (matches HF ngram-Q8_0 byte-for-byte by sha256). Medion download re-verifies against these same hashes (harness/fetch-model.sh).

## E7 — 2026-12-09 — x570 — flake inputs pinned
Commit 8e65fdf: flake.lock committed (upstream .gitignore line removed). Inputs: nixpkgs `c555305170f8bdcc9d420912c04cdf3d6d61d08c` (2026-12-01), flake-parts `63bf28d1422cb81de4e64a29cb4c7b92ca5d97fc` (2026-12-01). Verified by `nix flake metadata` in the Medion box (nixos/nix image, nix 2.36.0).
Build facts re-checked: package.nix:252 `GGML_NATIVE false`; `useRocm ? config.rocmSupport` with rocmSupport=true only in nixpkgs-instances.nix (.#rocm), so `.#vulkan` closure has no ROCm; LLAMA_STANDALONE=ON => tests built; LLAMA_TESTS_INSTALL=ON (CMakeLists.txt:142) => test-backend-ops installed to $out/bin.

## E8 — 2026-12-09 — Medion — model download + Vulkan build started (detached)
- Download: `medion --detach sh -c 'bash /job/src/harness/fetch-model.sh'` -> run 20261209-020202-c556 (box llama-cpp-rdna2-vulkan-497764216). Files land in /cache/models with SHA-256 re-verification.
- Build: `medion --pod build --recreate --image nixos/nix --detach sh -c 'nix build .#vulkan && nix copy --to file:///job/vulkan-store ...'` -> run 20261209-020532-bee4. Log shows substituting from cache.nixos.org (allowed source).
- First attempt at the build (run 20261209-020436-983c) failed: `nix: not found` (new pod defaulted to debian:stable-slim); recreated with --image nixos/nix. First download attempt (run 20261209-015933-757c) failed: `curl: command not found` on debian image; box recreated with nixos/nix which has curl+nix.
(Exit codes recorded when the runs end.)

## E9 — 2026-12-09 — Medion — model download complete and verified
Run 20261209-020202-c556 (box llama-cpp-rdna2-vulkan-497764216) ended EXIT 0 after 404 s. Decisive lines:
```
VERIFIED: mmproj-Qwen4-35B-A3B-BF16.gguf sha256=93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a size=902822048
ALL FILES VERIFIED
```
All three files in /cache/models: IQ3_XXS-00001-of-00002 (sha 6c9edd5e...), IQ3_XXS-00002-of-00002 = ngram Q8_0 (sha 537fac73...), mmproj BF16 (sha 93d26db1...). Hashes equal the x570 copies (E6).

## E10 — 2026-12-09 — RX 6600 specs verified against AMD product page
Source: https://www.amd.com/en/products/graphics/desktops/radeon/6000-series/amd-radeon-rx-6600.html (via web search, cross-checked with TechPowerUp).
Confirmed: 28 CUs (1792 SP), Navi 23 / gfx1032, RDNA 2; 8 GB GDDR6, 128-bit, up to 224 GB/s (14 Gbps); 32 MB Infinity Cache; PCIe 4.0 x8. Matches MISSION.md section 2. (No cooperative-matrix / integer-dot-product claim from AMD page — those come from RDNA2 ISA docs; re-verify when milestone 2/6 needs them.)

## E11 — 2026-12-09 — fork fix: webui no longer forced into the build graph
Problem: `.devops/nix/package.nix` defined `webui = stdenvNoCC.mkDerivation {...}` INSIDE the mkDerivation attrset; nixpkgs passes unknown attrset attributes through into the derivation environment, so webui became a build input even with useWebUi=false (its npm deps fetch from registry.npmjs.org — outside the mission allowlist).
Proof of problem: run 20261209-021021-5052 log listed `webui-0.0.0.drv` + `llama-cpp-vulkan-0.0.0.drv`; `nix derivation show` on the llama-cpp drv showed env `"webui":"/nix/store/qich5pv...-webui-0.0.0"` and webui in inputDrvs.
Fix: moved the `webui` derivation into the top-level `let` (outside mkDerivation); postPatch references `${webui}` only under `useWebUi`.
Proof of fix: run 20261209-021357-2681 log: `this derivation will be built:` (singular) `llama-cpp-vulkan-0.0.0.drv` — no webui. Build result recorded when it ends.
## E12 — 2026-12-09 — Medion — Qwen 4 graph op list exported
Command (box llama-cpp-rdna2-vulkan-497764216, pod build): `./result/bin/test-export-graph-ops -m /cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf -c 512 -o harness/ops-raw/tests.txt`
Output (decisive):
```
0.14.061.630 I pp: 148 unique ops, 5390 total nodes, 2186 skipped (view ops)
0.14.064.409 I tg: 124 unique ops, 5390 total nodes, 2186 skipped (view ops)
0.14.064.411 I 272 unique ops total
0.00.290.571 W model has unused tensor blk.40.nextn.hc_head_up.weight (size = 1179648 bytes) -- ignoring
```
Saved as harness/qwen4-ops.txt (272 test objects; 32 unique op codes). Op codes mapped via ggml.h enum: MUL_MAT(50), UNARY(28), MUL(28), MUL_MAT_ID(22), GET_ROWS(17), SCALE(13), RMS_NORM(13), ADD(13), CPY(11), FILL(8), ROPE(7), SET_ROWS(7), CONT(7), CONCAT(6), GLU(4), CLAMP(4), SUM_ROWS(4), SQRT(2), TOP_K_MASK(2), DSV4_HC_POST(2), DSV4_HC_PRE(2), LIGHTNING_INDEXER(2), GATED_DELTA_NET(2), SSM_CONV(2), FLASH_ATTN_EXT(2), DIV(2), TOP_K(2), ARGSORT(2), IM2COL(2), SOFT_MAX(2), REPEAT(2), DUP(2).
Note: "unused tensor blk.40.nextn..." — the MTP layer is not part of the pp/tg graphs; if milestone 4 enables MTP, verify its ops are covered (they are matmul-family). Small context (512) per MISSION.md milestone 1.
