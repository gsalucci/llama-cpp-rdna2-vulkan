# Mission: llama.cpp for the AMD RX 6600 over Vulkan, packaged as a Nix flake

You are building, in this folder (`~/Sources/llama-cpp-rdna2-vulkan`), three things:

1. **A llama.cpp fork** tuned to run **Qwen4-35B-A3B** through the **Vulkan** backend on an **AMD Radeon RX 6600**
   (AMD's RDNA 2 architecture, chip Navi 23, instruction set `gfx1032`, 8 GB of card memory) in a machine with
   **32 GB of system memory**.
2. **A test harness** that proves the fork correct and proves the memory plan fits, **on machines that have no
   RDNA 2 card**. This is the hardest part and it comes first.
3. **A Nix flake** that builds and runs the fork on the target machine.

Requirements for the runtime on the target (the owner's, not negotiable):

- **Context of at least 131,072 tokens.**
- **Image input**, with the vision projector (`mmproj`, 0.90 GB at BF16) kept in system memory and run on the
  processor (`--no-mmproj-offload`), so it takes no card memory.
- **At least 25 tokens per second of generation**, projected (see the speed projection gate), with the shipped
  default settings.
- **The highest-quality build that meets these.** Quality order from the model card: IQ3_XXS (100.2% of the base
  model), IQ3_S (98.4%), Q2_K_XL (96.0%), IQ2_S (95.3%). A smaller build is chosen only when the projection shows
  the larger one misses 25 tokens per second, and the evidence log says by how much.

The target machine is **never reachable**. Nobody will run anything on a real RX 6600 for you. Everything you claim
about it must come from the harness, and every number about its speed is a projection that you label as one.

---

## 0. How you work (read this every time you start or resume)

- **State lives in files, not in your memory.** Before anything else in every session, read `MISSION.md` (this
  file), `rdna2/STATE.md` and the last 40 lines of `rdna2/EVIDENCE.md`. After every step that changed something,
  update `rdna2/STATE.md`: current milestone, what is done, what is next, open problems. Keep it under 150 lines.
- **Evidence or it did not happen.** Every claim you write (a test passed, a size, a speed, a fit) gets an entry in
  `rdna2/EVIDENCE.md`: the date, the exact command, where it ran (x570 container, Medion box), and the decisive lines
  of its output, copied, not paraphrased. A claim without an evidence entry is false.
- **Gates are commands.** A milestone is done only when its gate command exits 0 and the run is in the evidence log.
  Never mark a gate passed because you expect it to pass.
- **Small steps.** One change, one build, one test, one commit. Commit messages say what changed and which gate
  proves it. Never commit a change whose gates you did not run.
- **When stuck** for three attempts on the same problem, write the problem, the three attempts and their outputs to
  `rdna2/BLOCKED.md`, then move on to the next milestone that does not depend on it. Do not loop.
- **Read before you write.** Before changing llama.cpp code, read the code you change and its callers. Before using
  a tool option or an environment variable, check it exists in the pinned version (grep the source or `--help`).
  This prompt was written on 2026-12-09; anything here about upstream code may have moved.

## 1. Hard rules

1. **No ROCm, no HIP, anywhere.** ROCm is AMD's compute stack and it is banned. No `GGML_HIP`, no `rocmPackages`,
   nothing from ROCm in the flake's closure. A harness check enforces this (milestone 7).
2. **No Python** in anything you write. Harness scripts are `bash`, or TypeScript run with `node` (type checked with
   `~/.local/share/pnpm/bin/tsc-rs`). Programs that drive llama.cpp internals are C++ inside the fork. Use `pnpm`,
   never `npm`, if you need a JavaScript package (you should not need one).
3. **No `sudo`, no system changes.** Nix runs only inside containers (`nixos/nix` image) or Medion build boxes.
   Nothing is installed on x570.
4. **Do not touch the running fleet.** On x570 you yourself run as a model served by `llama-swap` on the RTX 3060.
   Never stop, restart or use the `llama-swap` container, any container labeled `llmrt.lane=1`, the RTX 3060 or
   the RTX 2080 SUPER. Never edit `~/Sources/llmRuntime`.
5. **x570 is shared with you.** Your own model process holds about 41.7 GiB of x570's 62 GiB. Every container you
   start on x570 gets `--memory 8g --cpus 8`. Never load the Qwen 4 model on x570. Heavy builds (Mesa, llama.cpp in
   Nix) go to a Medion box.
6. **Downloads** only from: github.com/ggml-org/llama.cpp, gitlab.freedesktop.org/mesa/mesa, the NixOS binary cache
   and nixpkgs, Docker Hub images `nixos/nix` and `alpine`, and huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF.
7. **Never present a projection as a measurement.** Speed on the RX 6600 can only be projected. Write "projected"
   next to every such number, with its formula and inputs.

## 2. Facts measured on 2026-12-09 (re-check any you rely on)

### Machines you may use

| Machine | What it is | Use it for |
|---|---|---|
| **x570** (you are here) | Ryzen 9 5900X, 12 cores, 62 GiB; RTX 2080 SUPER and RTX 3060 (both off limits); Void Linux; docker; no Nix | Editing, git, small containers (max 8 GiB, 8 cores) |
| **Medion** (build box) | Ryzen 7 3700X, 8 cores / 16 threads, 31 GiB; **RTX 2080 with 8 GB**; boxes capped at **24 GiB** of memory | Nix builds, and every run of the real model |

Medion is the closest match to the target's memory envelope: an 8 GB card and a box limit of 24 GiB, which is
*stricter* than the target's 32 GB. A plan that fits there fits the target, as long as you account for the
difference between the NVIDIA driver's memory use and RADV's (section 4, milestone 4).

How to use Medion: read `~/.claude/skills/medion-build/SKILL.md` and `~/.claude/skills/box/SKILL.md` first. In
short: from inside this git repository, `medion <command>` (or `box --host medion <command>`) syncs the repository
to `/job/src` in your box and runs the command there. `--gpu` gives the box the RTX 2080 (check `vulkaninfo` inside
it; the NVIDIA Vulkan driver may need `NVIDIA_DRIVER_CAPABILITIES=all`). `--detach` for long runs. The box writes
only under `/job` and `/cache`; `/cache` survives between calls. Gate on exit codes, never on a pipe.

### The model

On x570 in `~/Sources/Strata-data-qwen4/gguf/` (read its `README.md`, the publisher's model card):

- `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf`, 15.54 GB: architecture `qwen4exp`, 911 tensors.
- `Qwen4-35B-A3B-UD-Q6_K_XL-00002-of-00002.gguf`, 21.76 GB: despite its name this is the shared **n-gram table**
  `per_layer_token_embd.weight` at Q8_0 (160,003,584 rows of 128 values, 20.27 GiB).
- Do not copy these to Medion. Download the same build into the box's `/cache` from the Hugging Face repository
  above with `curl -L` on `https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/main/<file>`, and
  check each file's SHA-256 against the repository's metadata and against `sha256sum` of the x570 copy. Download
  the vision projector `mmproj-Qwen4-35B-A3B-BF16.gguf` the same way. Download another build (IQ3_S, Q2_K_XL,
  IQ2_S) only when the build rule in the requirements calls for it. The n-gram table serves every build: name it
  as the build's file 2 of 2 with a link, as the model card shows, or load it with `--ple`.

Architecture, from the file header: 40 layers plus 1 multi-token-prediction layer; hidden size 2048; 256 experts,
8 used per token, expert width 512, one shared expert; 30 layers are Gated DeltaNet linear attention (recurrent
state, convolution kernel 4, state size 128) and every 4th layer is sparse attention (16 query heads, 2 key-value
heads of size 256, a top-2048 "lightning indexer", key-value compression ratio 4); 4-stream hyper-connections;
trained context 1,048,576 tokens.

Sizes of the IQ3_XXS build (from the header): **routed experts 11.70 GiB**; everything else 2.76 GiB, of which the
token embedding is 0.947 GiB (BF16) and the output head 0.389 GiB (Q6_K). The model card says llama.cpp keeps the
token embedding in system memory and reads the n-gram table from the disk through a memory map, a few rows per
token, so neither needs card memory. Other builds of the same model (bits per weight / size on the card per the
card): IQ2_S 2.75 / 11.88 GB, Q2_K_XL 3.00 / 12.96 GB, IQ3_XXS 3.25 / 14.03 GB, IQ3_S 3.50 / 15.11 GB. The card
reports IQ3_XXS at 100.2% of the base model's benchmark average and IQ3_S at 98.4% (the difference is noise).

### llama.cpp upstream

- Qwen 4 support was merged on 2026-12-03 (pull request 33626, commit `74e7f446`). Latest tag on 2026-12-08:
  `b13083`. Pin a tag that contains `74e7f446` and record it.
- Every operation `src/models/qwen4exp.cpp` uses appears in `ggml_backend_vk_device_supports_op`, including
  `GATED_DELTA_NET`, `SSM_CONV`, `LIGHTNING_INDEXER`, `TOP_K`, `DSV4_HC_*`. A case label is not proof: some
  cases refuse certain types or shapes. `tests/test-backend-ops.cpp` covers these operations.
- The Vulkan backend detects `vk_device_architecture::AMD_RDNA2` and picks code paths from it. It reads many
  `GGML_VK_*` environment variables, among them `GGML_VK_PIPELINE_STATS` (per-pipeline compiler statistics),
  `GGML_VK_DISABLE_COOPMAT`, `GGML_VK_DISABLE_INTEGER_DOT_PRODUCT`, `GGML_VK_FORCE_MMVQ`, `GGML_VK_DISABLE_MMVQ`,
  `GGML_VK_PERF_LOGGER`, `GGML_VK_MEMORY_LOGGER`. Read what each does in the pinned source before using it.
- Upstream ships `flake.nix` and `.devops/nix/package.nix` with a `useVulkan` option (and a `useRocm` option that
  must stay false). **Extend these; do not write a flake from scratch.**

### Mesa (the AMD Vulkan driver RADV, its shader compiler ACO, and the processor-based driver lavapipe)

- Mesa 26 **removed** `RADV_FORCE_FAMILY` / `AMD_FORCE_FAMILY`; Mesa 26.3.1 prints
  `AMD_FORCE_FAMILY=<family> has been removed. Please use AMDGPU drm-shim now.`
- The replacement is the **amdgpu drm-shim**: Mesa built with `-Dtools=drm-shim` produces
  `libamdgpu_noop_drm_shim.so`. With `LD_PRELOAD=<path>/libamdgpu_noop_drm_shim.so AMDGPU_GPU_ID=navi21`, RADV
  initializes as if that card were present: device properties, features and pipeline compiles are real, but nothing
  executes (every submission is a no-op). Read `src/amd/drm-shim/README.md` in the pinned Mesa.
- The shim's device list (`src/amd/common/amdgpu_devices.c`) has `navi21` (RX 6800/6900, `gfx1030`, RDNA 2) but
  **not `navi23`**. `gfx1030` and `gfx1032` share the RDNA 2 instruction set, so shader compiles for `navi21` are
  the RDNA 2 compiles. Do not patch Mesa's device table unless you measure a difference that requires it.
- lavapipe runs Vulkan on the processor. It executes shaders for real, so it is the reference for numerical
  correctness without any card. Its subgroup size is small (8 or 16), not RDNA 2's 32 or 64.

### The target (verify these from AMD's specification page and record the source)

RX 6600: 28 compute units, 8 GB GDDR6 on a 128-bit bus (224 GB/s), 32 MB Infinity Cache, PCI Express 4.0 with
8 lanes, no matrix-multiply instructions (no `VK_KHR_cooperative_matrix`), integer dot-product instructions present.
The target's processor, memory speed and operating system are unknown: the build must pick processor kernels at
run time, and must run on NixOS and on any Linux with Nix.

## 3. What "done" means (acceptance, written before any code)

`harness/run-all.sh` exits 0, and `rdna2/REPORT.md` exists with every section below filled from evidence. The
script runs these gates in order and stops at the first failure:

| Gate | Where | Passes when |
|---|---|---|
| **no-ROCm gate** | x570 container | the flake's runtime closure (`nix path-info -r`) contains no path matching `rocm`, `hip`, `hsa`, `amdgpu-pro` |
| **correctness gate** | x570 container | `test-backend-ops -b Vulkan0` passes for every operation and type the Qwen 4 graph uses (list built in milestone 1), on lavapipe, with the settings the RX 6600 would get (no matrix-multiply extensions) |
| **RDNA 2 compile gate** | x570 container | on drm-shim `navi21`, the backend detects `AMD_RDNA2`, creates every pipeline the Qwen 4 graph needs without error, and no pipeline spills registers to memory unless listed in `harness/allowed-spills.txt` with a reason |
| **memory plan gate** | x570 | the memory calculator's plan for the chosen build, 131,072 tokens of context, the vision projector in system memory and the offload split fits the RX 6600 (card memory ≤ 7.0 GiB of the 8 GB, process system memory ≤ 24 GiB) |
| **speed projection gate** | x570 | `harness/project.ts` projects at least 25 tokens per second of generation on the RX 6600 for the chosen build with the shipped defaults, after a 4,096-token prompt, using the conservative inputs defined in milestone 6; it also reports the figure after a 131,072-token prompt |
| **rehearsal gate** | Medion box, RTX 2080 8 GB, 24 GiB cap | the real model loads with the plan's exact flags, answers the known-answer prompts (text and images), matches the processor-only reference within the divergence threshold, runs a long-context prompt, and no operation outside the routed experts falls back to the processor (the token embedding and n-gram table lookups excepted: llama.cpp places those on the processor by design) |
| **flake gate** | x570 container and Medion box | `nix flake check` passes (it runs the no-ROCm gate, the correctness gate and the RDNA 2 compile gate); `nix build .#default` gives `llama-server`, `llama-cli`, `llama-bench` wrapped to use the flake's own Mesa RADV |

Numbers you fix in milestone 0 and never loosen afterwards: the divergence threshold (Kullback-Leibler divergence of the output distribution) (start from the median and
99th percentile that IQ3_XXS gets against itself on two runs, plus a margin you justify), the known-answer set
(at least 12 prompts with exact expected answers, including arithmetic, code, a fact buried at depth in a long
prompt, and at least 2 images generated at run time with known text in them, for example white 640x200 pixels with
"HERON 7421" in black), the long-context length (131,072 tokens), and the speed target (25 tokens per second).

## 4. Milestones (in this order; do not start one before the previous gate passed, except where noted)

**Milestone 0. Repository, state, acceptance.**
`git init`, add `https://github.com/ggml-org/llama.cpp` as remote `upstream`, fetch the pinned tag, create branch
`rdna2` from it, keep `MISSION.md` and `AGENTS.md` at the root. Create `rdna2/STATE.md`, `rdna2/EVIDENCE.md`,
`harness/`. Write `harness/run-all.sh` with all seven gates as stubs that **fail**. Write the known-answer set and the
thresholds file. Commit. Gate: `harness/run-all.sh` runs and fails at the no-ROCm gate with a clear message.

**Milestone 1. Correctness without any card (correctness gate).**
Build a Nix-based container image (or a `nix develop` shell in a `nixos/nix` container) with the pinned llama.cpp,
Mesa lavapipe and `vulkan-tools`. Extract the exact list of operations, types and shapes the Qwen 4 graph uses:
run the model graph on the processor backend with a small context in a Medion box (`llama-cli` with
`GGML_SCHED_DEBUG=2` or a small C++ tool in the fork that walks the graph) and save it as
`harness/qwen4-ops.txt`. Run `test-backend-ops` for that list on lavapipe with `GGML_VK_DISABLE_COOPMAT=1`
`GGML_VK_DISABLE_COOPMAT2=1` (the RX 6600 has neither). Every failure is a bug to fix in the fork or a test to
explain in the evidence log. Note: lavapipe's subgroup size differs from RDNA 2's; see milestone 2.

**Milestone 2. Compiling for the real RDNA 2 instruction set (RDNA 2 compile gate).**
Build Mesa from the pinned nixpkgs with `-Dtools=drm-shim` and the `amd` and `swrast` Vulkan drivers (a Nix
override, built in a Medion box). Under the shim with `AMDGPU_GPU_ID=navi21`, run `vulkaninfo` and save the device
profile as `harness/navi21-profile.json`. Then run the fork's Vulkan backend initialization on that device with
`GGML_VK_PIPELINE_STATS` and make the harness record, per pipeline: vector and scalar registers, spills, shared
memory, waves per execution unit (occupancy), instruction count. Save as `harness/rdna2-pipelines.tsv`. This file is your performance
instrument for the rest of the mission. If backend initialization fails because the shim does not back memory
allocations, write a small C++ tool in the fork that creates the pipelines only.
Subgroup sizes: any shader path that runs only on RDNA 2 must take its subgroup size as a specialization constant,
so that the same SPIR-V is executed for correctness at sizes lavapipe and the RTX 2080 support (8, 16, 32) and is
compiled for 64 under the shim.

**Milestone 3. The memory plan (memory plan gate).** Can start in parallel with milestone 2.
Write `harness/memplan.ts` (node, no dependencies): it reads GGUF headers (tensor names, types, sizes, the model's
hyperparameters) and computes, for a given build, context length, batch sizes and offload split: weights in card
memory, attention cache and recurrent state, compute buffers (take these from llama.cpp's own log of buffer sizes,
measured in milestone 5, not guessed), weights in system memory, and the n-gram table's resident pages. Give it a
self-test with numbers you computed by hand for one small case. Inputs fixed by the requirements: 131,072 tokens
of context, the vision projector and its compute buffer in system memory. Use it to choose: the attention cache
type (f16 or q8_0; q8_0 only if it passes the divergence threshold), and how many expert layers stay on the card
(`--n-cpu-moe` or `-ot` rules). The build is chosen by the rule in the requirements (highest quality that meets
25 tokens per second), which needs the projection from milestone 6; start with IQ3_XXS.
A first estimate made on 2026-12-09, to check your calculator against, not to copy: per token, the 10 attention
layers store keys and values (2 heads of 256, both) plus an indexer row (raw and pooled key, 128 each), which is
25,600 bytes at f16, so 3.36 GB at 131,072 tokens (2.10 GB with q8_0 keys and values). Each new token reads only
the top 2,048 positions plus the tail in those layers, so long context costs memory, not much speed. Card budget: 7.0 GiB usable of the 8 GB (the desktop and the driver take the rest;
record your reasoning). Gate: the plan fits; write it to `rdna2/memplan.md`.

**Milestone 4. Rehearsal on Medion (rehearsal gate).**
Run the fork in a Medion box with `--gpu`, the plan's exact flags, and the box's 24 GiB cap. Checks:
the model loads; card memory in use stays under the plan's number (read it from llama.cpp's memory logger and from
`nvidia-smi`); every known-answer prompt is answered correctly at temperature 0; `llama-perplexity` with
`--kl-divergence` against a processor-only reference of the same build on a fixed text (the reference logits are
computed once in a box and cached in `/cache`) stays under the threshold; the long-context prompt finds its buried
fact; the image prompts are read correctly with the projector on the processor; the count of graph splits shows no
operation outside the routed experts on the processor; speculative decoding with the model's own
multi-token-prediction layer produces the same text as without it at temperature 0, and you record its draft
acceptance rate on the known-answer prompts and on a code prompt (the rate depends on the model, not the card, so
it is a real input to the projection).
Write down where the NVIDIA driver's memory overhead differs from what RADV would need, and keep a margin for it.

**Milestone 5. Baseline.** Run every gate on the unmodified pinned upstream with the plan's flags. Record the
baseline numbers: `rdna2-pipelines.tsv`, rehearsal speeds on Medion (prompt and generation tokens per second; these
are Medion numbers, not RX 6600 numbers), and the projection (milestone 6). Commit the baseline as a tag
`baseline-<upstream tag>`.

**Milestone 6. Optimization loop.**
Each change: one hypothesis, one commit, all gates green, and a measured effect on an instrument that predicts the
RX 6600: the RDNA 2 compile statistics (fewer spills, fewer registers so more waves per execution unit (occupancy), fewer instructions in
the hot shaders), bytes moved per generated token, or Medion measurements of parts that do not depend on the card
(processor-side expert computation, n-gram table reads, transfers). A change with no measurable effect on any
instrument is reverted. Hypotheses to test first (they are hypotheses, not instructions):
- Which matrix-vector path compiles best on RDNA 2 for the i-quant types this build uses (IQ3_S, IQ3_XXS, IQ2_*):
  the integer dot-product path or the float path (`GGML_VK_FORCE_MMVQ` / `GGML_VK_DISABLE_MMVQ`), per type.
- Subgroup size choice per hot shader on RDNA 2 (wave32 or wave64) as the compile statistics show it.
- The Gated DeltaNet and sparse-attention shaders: register use and spills at RDNA 2 settings.
- Expert placement: which layers' experts stay in card memory (the plan's split), and the prompt-processing batch
  above which the processor-side experts are better shipped to the card (`GGML_OP_OFFLOAD_MIN_BATCH`), given
  PCI Express 4.0 with 8 lanes.
- n-gram table reads during prompt processing on a cold page cache (memory-map advice, read-ahead).
- Processor kernels chosen at run time for an unknown processor (`GGML_BACKEND_DL` with the processor variants).
- **Graphics-card jobs (dispatches) per generated token.** This model runs many small operations per token
  (hyper-connections, Gated DeltaNet, the indexer), and each one is a separate job on the card with a fixed cost.
  A first budget made on 2026-12-09 says this fixed cost decides whether 25 tokens per second is reached: with 5 ms of
  fixed cost per token, every build projects 39 to 46 tokens per second; with 20 ms they drop to 25 to 27
  (DDR4-3200 system memory). Count dispatches per token (`GGML_VK_PERF_LOGGER` on Medion counts what the graph submits;
  the count does not depend on the card), and reduce them with fusions the backend already has or new ones. This is
  the main lever for the speed target.
- **Multi-token prediction on by default** if its measured acceptance rate makes it a net gain.

The projection, `harness/project.ts` (node, no dependencies, with a self-test): generation tokens per second on the
RX 6600 = 1 / (card bytes per token / (224 GB/s x card efficiency) + processor bytes per token / (target memory
bandwidth x processor efficiency) + dispatches per token x cost per dispatch), multiplied by the speedup the
measured draft acceptance rate gives when multi-token prediction is on. Conservative inputs, used by the speed
projection gate: card efficiency 0.70; target memory dual-channel DDR4-3200 (51.2 GB/s theoretical) at the
efficiency you measure on Medion's DDR4; cost per dispatch on RADV that you justify from a cited public source,
never lower than the cost you measure on Medion. Prompt speed the same way with the compute-bound terms. Every
input is a measured number or a labeled assumption; the report shows the projection under each assumption you
varied.

**Milestone 7. The flake (flake gate, no-ROCm gate).**
Extend upstream's `flake.nix` and `.devops/nix/package.nix`:
- `packages.default`: the fork with `useVulkan = true`, `useRocm = false`, `GGML_NATIVE = false`, processor
  variants selected at run time; binaries wrapped so they use the flake's own pinned Mesa RADV
  (`VK_DRIVER_FILES` pointing at the flake's `radeon_icd` file) and its Vulkan loader. Only the kernel driver
  `amdgpu` comes from the target system. This way the driver the harness compiled against is the driver the
  target runs.
- `apps.default`: `llama-server` with the plan's flags as defaults (131,072 tokens of context, the projector on the
  processor, multi-token prediction if the evidence says so), the model, n-gram table and projector paths as
  arguments.
- `apps.doctor`: checks on the target, before a run, that the device is RDNA 2 through RADV, that card and system
  memory match the plan, and prints what it found. It must also run under the drm-shim in `nix flake check`.
- `checks`: the no-ROCm, correctness and RDNA 2 compile gates, hermetic (no network, no card), so `nix flake check` runs them in any container.
- The flake must work on NixOS and on another Linux with Nix; say in the report what the target needs (kernel
  `amdgpu` driver, access to `/dev/dri/renderD*`, nothing else).

**Milestone 8. The report, `rdna2/REPORT.md`.**
Sections: what the fork changes and why (one line per commit with its measured effect); the memory plan with
numbers; a table of what was verified where (lavapipe, drm-shim RDNA 2 compiles, Medion rehearsal) and what was
**not** verifiable without the card; the projection with formula, inputs and their sources; how to run it on the
target (`nix run`, flags, the doctor); known risks, each with what would detect it on the target.

## 5. Things that must not happen

- A gate edited to pass instead of the code being fixed. Thresholds and the known-answer set are frozen after
  milestone 0; changing one needs an entry in `rdna2/EVIDENCE.md` with the reason, and it must be stricter, never
  looser.
- A Medion run without the 24 GiB cap or with the model in more card memory than the plan says.
- A shader change that passes the RDNA 2 compile gate without passing the correctness gate (numerically correct).
- Any speed number for the RX 6600 without the word "projected".
- Starting the optimization loop before the baseline (milestone 5) is committed.
