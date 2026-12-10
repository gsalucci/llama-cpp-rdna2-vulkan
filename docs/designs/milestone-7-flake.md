# Milestone 7 design: the flake (packages, apps, doctor, hermetic checks)

Extends upstream's `flake.nix` and `.devops/nix/package.nix` (MISSION.md:265-279). Does not write a flake from
scratch. Target: x86_64-linux, RX 6600 (RDNA 2, gfx1032) over Vulkan, no ROCm anywhere.

## What changes

1. **`packages.default`** becomes the fork built with `useVulkan = true`, `useRocm = false`,
   `GGML_NATIVE = false` (already false upstream), processor kernels picked at run time, and every binary
   wrapped so it uses the flake's own pinned Mesa RADV. Only the kernel driver `amdgpu` comes from the target.
2. **`apps.default`** runs `llama-server` with the milestone-3 plan flags as defaults; the model, n-gram table
   and projector are arguments.
3. **`apps.doctor`** checks on the target, before a run, that the device is RDNA 2 through RADV and that card
   and system memory match the plan, and prints what it found. It also runs under the drm-shim inside
   `nix flake check`.
4. **`checks`** gains three hermetic gates (no-ROCm, correctness, RDNA 2 compile) so `nix flake check` runs
   them in any container with no network and no card.

## Decisions

### D1. Where the wrapping lives — a new module, not package.nix's default path

`package.nix` is upstream's and is consumed by other flake users; hard-coding the flake's Mesa into it would
change behaviour for everyone. Instead a new module `.devops/nix/rdna2.nix` (imported by `flake.nix`) defines:

- `mesaRadV` = `pkgs.mesa` (nixpkgs mesa's default Vulkan drivers already include the `amd`/RADV driver and
  swrast/lavapipe — proven by `harness/build-m2.nix` and `harness/build-testdeps.nix`). It provides
  `share/vulkan/icd.d/radeon_icd.x86_64.json` and `lvp_icd.x86_64.json`.
- `mesaDrmShim` = `pkgs.mesa.overrideDerivation` appending `-Dtools=drm-shim` (the same override as
  `harness/build-m2.nix`), which produces `lib/libamdgpu_noop_drm_shim.so`.
- `wrappedVulkan` = a derivation over the Vulkan `llama-cpp` package that wraps each `bin/*` executable.

The Vulkan build carries `useWebUi = false`: the web UI's npm deps come from registry.npmjs.org, outside the
mission's download allowlist (MISSION.md:61-62), the same reason `harness/build-vulkan.nix` already uses it, and
the mechanism proven in commit 312650b (E11): with `useWebUi = false` the webui derivation is never forced
(`package.nix` references it only under `useWebUi`), so nodejs never enters the build graph.

`packages.default` is set to `wrappedVulkan` applied to the Vulkan build. `packages.vulkan` is kept as the
unwrapped Vulkan build so `.override { useVulkan = true }` still has a raw target. The module owns
`packages.default`, `packages.vulkan`, `checks`, `apps.default` and `apps.doctor`; `flake.nix` no longer sets
those keys, so flake-parts merges distinct keys and never has to merge two derivations under one name (the
jetson-support precedent). The MPI and SYCL variants stay on the raw package, not the wrapped default, so
wrapping does not corrupt them.

### D2. How the binaries are wrapped

A `runCommand`/`stdenvNoCC.mkDerivation` that takes the Vulkan package and `mesaRadV`, copies the package's
output, and for every executable in `bin/` runs `makeWrapper` with:

- `--set-default VK_DRIVER_FILES <flake radeon ICD>` — the loader reads this and loads only the flake's RADV.
  `--set-default` (not `--set`) so a user can still override on an unusual system; the default is the flake's
  driver, which is the mission's requirement ("the driver the harness compiled against is the driver the
  target runs").
- `--prefix LD_LIBRARY_PATH :` with `vulkan-loader/lib` and `mesaRadV/lib`, so `libvulkan.so.1` and the RADV
  driver's own dependencies resolve even if the binary carries no rpath. (The gate scripts already set
  `LD_LIBRARY_PATH` for the server, so this pattern is proven on Medion.)

The radeon ICD path is found at wrap time by globbing `share/vulkan/icd.d/*radeon*.json` inside the Mesa
output, so it is correct on any system without hard-coding the architecture.

### D3. The hermetic checks

`nix flake check` builds each `checks.<system>.<name>` as a derivation; the build sandbox has no network and no
card. The three gates are re-expressed as derivations that reproduce the harness gate logic with the flake's
own inputs (no dependence on the rdna2-gate container layout):

- **no-ROCm**: a derivation over `packages.default` that scans every ELF file in the output with `readelf -d`
  and fails if any `DT_NEEDED`/`SONAME` matches `rocm|hip|hsa|amdgpu-pro` (case-insensitive), plus an
  evaluation-time guard that throws if the default package is ever built with `useRocm = true`. This is
  hermetic and checks the actual runtime linkage. The out-of-sandbox `nix path-info -r` version stays in
  `harness/gates/no-rocm.sh` (run by `run-all.sh`) as the empirical backstop.
- **correctness**: a derivation that runs `test-backend-ops -b Vulkan0 --test-file <qwen4-ops.txt>` on the
  lavapipe ICD with `GGML_VK_VISIBLE_DEVICES=0`, `GGML_VK_DISABLE_COOPMAT=1`, `GGML_VK_DISABLE_COOPMAT2=1`,
  `GGML_TEST_SEED=1234`, and applies the same tolerated-artifact classification as `harness/gates/correctness.sh`
  (bash + grep only). Inputs: `packages.default` (for `test-backend-ops`), `mesaRadV` (lavapipe ICD), and
  `harness/qwen4-ops.txt` carried into the derivation's source.
- **RDNA 2 compile**: a derivation that runs `test-backend-ops perf -b Vulkan0 --test-file <qwen4-ops.txt>`
  under the drm-shim (`LD_PRELOAD=<shim> AMDGPU_GPU_ID=navi21 VK_ICD_FILENAMES=<radeon ICD>`), checks
  `architecture: AMD_RDNA2`, no pipeline-creation errors, and the spill allowance against
  `harness/allowed-spills.txt`. Perf mode (no CPU comparison) because the shim drops staging copies
  (E18). Inputs: `packages.default`, `mesaDrmShim`, `mesaRadV`, the op list and the spill list.

The three checks are scoped to `x86_64-linux` (the target and the gate container); the ICD names and the shim
are x86_64. On other systems they are omitted rather than built wrongly.

### D4. apps.default — the server with plan flags as defaults

The plan flags are machine-independent except the three model paths. The app is a wrapper script that:

- Reads the model path from the first argument, or from `LLAMA_MODEL`; the n-gram table from `LLAMA_PLE`
  (default: none) and the projector from `LLAMA_MMPROJ` (default: none). Missing model → clear error.
- Runs the wrapped `llama-server` with the shipping flags as defaults:
  `-ngl 42 -cmoe --no-mmproj-offload -c 131072 --parallel 1 -lv 4 --image-min-tokens 1024 --spec-type
  draft-mtp`, plus `-m`, `--ple`, `--mmproj` when the paths are given. Extra arguments after `--` are passed
  through to `llama-server` so any flag can be overridden.

`--spec-type draft-mtp` ships because the evidence says so (E30: MTP is a modest net gain, 1.12x; the model
ships its own MTP head, no separate draft model).

The shipping flags are the memory-approved plan (rdna2/memplan.md, milestone 3), not a speed-optimized choice:
the 25 tokens-per-second target is not reachable within the 7 GiB card budget with these flags (E32, E33,
rdna2/BLOCKED.md). The app reports the plan's flags and the finding stands; the offload split and budget choice
is the owner's.

### D5. apps.doctor — pre-flight check, runs under the shim too

A bash script in the flake that uses `vulkaninfo` (from `vulkan-tools`) against the flake's RADV ICD:

- The doctor does not detect the shim. The caller passes the shim explicitly: under the drm-shim it is invoked
  with `LD_PRELOAD=<shim> AMDGPU_GPU_ID=navi21`; on the target it runs with the plain RADV ICD and no preload.
  The same script works in both because the shim is entirely in the caller's environment.
- Checks, and prints each: Vulkan device present; `driverName` contains `radv`; `vendorID` is AMD (4098); the
  device is a RDNA 2 navi chip (deviceName matches `NAVI2`). System RAM total from `/proc/meminfo` is
  hard-checked against the plan's 18.6 GiB budget when readable, and reported best-effort when not (a build
  sandbox may not expose it). Card memory is reported best-effort: the pinned `vulkaninfo` does not expose
  memory-heap sizes, so the model load (rehearsal / flake gate) is the authoritative card-memory check against
  the 7.0 GiB budget.
- Exits 0 when the device is RDNA 2 through RADV and system memory is sufficient. Under the drm-shim the device
  is navi21 (RDNA 2, 16 GiB) and the box has enough RAM, so the doctor exits 0 inside `nix flake check` — it is
  a smoke test there, and a real gate on the target.

### D6. The two upstream packages that broke `nix flake check` (resolved, E34)

`nix flake check` evaluates every package output, and two upstream packages fail evaluation on x86_64-linux
with the locked nixpkgs — both predating the mission (verified at the design-doc commit and at tag
baseline-b13083):

- **windows**: the default `useWebUi ? true` forces the webui derivation, whose nodejs is refused on the
  x86_64-windows host platform. Fixed with `.override { useWebUi = false; }` — the same allowlist reason as the
  Vulkan package and the mechanism proven in commit 312650b (E11).
- **sycl**: needs `intel-oneapi-toolkit`, which is unfree (intel-eula, issl, asl20) and refused by this flake's
  nixpkgs instance; even with unfree allowed its sources come from Intel's download servers, outside the
  mission's allowlist, and upstream's own sycl CI does not use the flake. Removed from the package set rather
 than enabled: allowing unfree software is a policy decision the owner has not made, and the package cannot be
  built under the mission's constraints anyway. The flake keeps every package that can be built from the
  allowlist.

## Open risks

- **Heavy builds.** `nix flake check` builds the Vulkan package plus Mesa twice (plain + drm-shim) and runs
  test-backend-ops twice. Cold this is slow; on Medion the closure is already extracted. Acceptable: the
  mission requires hermetic checks.
- **rpath assumption.** The wrapper relies on `LD_LIBRARY_PATH` rather than rpath for the loader; if the
  binaries already carry a correct rpath the prefix is harmless. NOT yet verified: the wrapped server has not
  been run on Medion (the milestone-7 build was still running when this was written); the flake gate's
  `nix build .#default` + wrapper inspection is the verification.
- **RDNA 2 detection is a name heuristic** (`NAVI2` in the vulkaninfo device name). The authoritative check is
  the fork's own `architecture: AMD_RDNA2`, which the compile gate already does; the doctor's check is a
  pre-flight signal, not proof.
- **no-ROCm scan scope.** The in-sandbox scan covers the package output's ELF files; the full transitive
  closure is covered by the eval-time `useRocm` guard and the out-of-sandbox `nix path-info -r` gate. A ROCm
  path could only enter the closure through a build input, which the guard forbids.

## Verification

- `nix build .#default` yields `llama-server`, `llama-cli`, `llama-bench`; the wrapped binaries carry
  `VK_DRIVER_FILES` at the flake's radeon ICD (checked by inspecting the wrapper and running it).
- `nix flake check` passes (builds the three hermetic checks).
- `apps.doctor` exits 0 under the drm-shim inside the check (navi21, RDNA 2). On Medion against the real RTX
  2080 — a non-RDNA2 card — the doctor must report that plainly and fail, not pass silently; that is the
  doctor's correct behavior on a non-target machine, not a gate failure.
- The Medion run of the wrapped `apps.default` server loads the model with the plan flags and answers a
  known-answer prompt (the rehearsal already proves the flags; this proves the wrapping).