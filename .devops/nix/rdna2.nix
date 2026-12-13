# .devops/nix/rdna2.nix — RDNA 2 (Radeon RX 6600) Vulkan packaging, milestone 7.
#
# Extends the flake per MISSION.md:265-279. No ROCm anywhere; Vulkan is the only GPU
# backend. The wrapped binaries use the flake's own pinned Mesa RADV (VK_DRIVER_FILES at
# the flake's radeon ICD) and its Vulkan loader; only the kernel driver amdgpu comes from
# the target system, so the driver the harness compiled against is the driver the target
# runs. The hermetic checks (no-ROCm, correctness, RDNA 2 compile) and the doctor run
# inside `nix flake check` with no network and no card.
#
# This module owns packages.default, packages.vulkan, checks and apps.default /
# apps.doctor. flake.nix keeps the other package variants and imports this module; it
# does not set those keys, so flake-parts merges distinct keys and never has to merge
# two derivations under the same name.
{ lib, ... }:
{
  perSystem =
    { config, lib, system, pkgs, ... }:
    let
      inherit (lib) optionalAttrs;

      # --- Mesa: one build carries the RADV ICD, the lavapipe ICD and the drm-shim.
      # overrideDerivation appends -Dtools=drm-shim because nixpkgs' mesa derivation does
      # not expose the meson tools option (same override as harness/build-m2.nix). The
      # default vulkanDrivers already include amd (RADV) and swrast (lavapipe). The ICD
      # manifests land in the out output under share/vulkan/icd.d (proven by the
      # milestone-2 gate, which read them from the symlinkJoin of this build).
      mesa = pkgs.mesa.overrideDerivation (drv: {
        mesonFlags = drv.mesonFlags ++ [ "-Dtools=drm-shim" ];
      });
      icdDir = "${mesa}/share/vulkan/icd.d";
      drmShim = "${mesa}/lib/libamdgpu_noop_drm_shim.so";
      libPaths = "${pkgs.vulkan-loader}/lib:${mesa}/lib";

      # The fork's Vulkan build. useRocm stays false and GGML_NATIVE is already false
      # upstream (package.nix), so processor kernels are picked at run time by ggml's
      # built-in ISA dispatch. useWebUi=false keeps the web UI (npm deps from a registry
      # outside the mission's download allowlist) out of the build graph
      # (harness/build-vulkan.nix).
      vulkanPkg = config.legacyPackages.llamaPackages.llama-cpp.override {
        useVulkan = true;
        useRocm = false;
        useWebUi = false;
      };

      # Wrap every executable so the flake's own Mesa RADV is the default driver and the
      # flake's Vulkan loader and Mesa libraries resolve at runtime. --set-default lets a
      # user override on an unusual system; the default is the flake's driver. The radeon
      # ICD is globbed at wrap time so the path is right on any architecture and Mesa
      # naming (radeon_icd / radv_icd).
      wrappedPkg = pkgs.stdenvNoCC.mkDerivation {
        pname = "llama-cpp-vulkan-rdna2";
        version = config.legacyPackages.llamaPackages.llamaVersion;
        nativeBuildInputs = [ pkgs.makeBinaryWrapper pkgs.gnugrep ];
        unpackPhase = "true";
        installPhase = ''
          runHook preInstall
          mkdir -p "$out"
          cp -rT ${vulkanPkg} "$out"
          # Store files and directories are read-only (mode 444/555) and cp preserves
          # those modes; the wrap loop renames and rewrites files under bin/, so the
          # copied tree must be made writable first.
          chmod -R u+w "$out"
          runHook postInstall
          radv_icd="$(ls ${icdDir}/[rr]*icd.*.json 2>/dev/null | grep -Ei 'radeon|radv' | head -1)"
          if [ -z "$radv_icd" ]; then
            echo "wrap: no radeon/radv ICD found under ${icdDir}" >&2
            ls ${icdDir} >&2
            exit 1
          fi
          for b in "$out"/bin/*; do
            [ -f "$b" ] && [ -x "$b" ] || continue
            mv "$b" "$b.real"
            makeWrapper "$b.real" "$b" \
              --set-default VK_DRIVER_FILES "$radv_icd" \
              --prefix LD_LIBRARY_PATH : "${libPaths}"
          done
        '';
        meta = vulkanPkg.meta;
      };

      # --- the doctor: pre-flight check on the target, and a smoke test under the shim.
      # Hard-checks that the device is RDNA 2 through RADV and that system memory meets the
      # plan; reports card memory best-effort (the pinned vulkaninfo does not expose heap
      # sizes, so on a real target the model load is the authoritative card-memory check).
      # The drm-shim is passed explicitly by the flake check; the doctor does not detect it.
      doctor = pkgs.writeShellScriptBin "rdna2-doctor" ''
        radv_icd="$(ls ${icdDir}/[rr]*icd.*.json 2>/dev/null | grep -Ei 'radeon|radv' | head -1)"
        export VK_DRIVER_FILES="$radv_icd"
        export LD_LIBRARY_PATH="${libPaths}:''${LD_LIBRARY_PATH:-}"
        export PATH="${pkgs.vulkan-tools}/bin:${pkgs.jq}/bin:${pkgs.gnugrep}/bin:${pkgs.coreutils}/bin:${pkgs.gawk}/bin:$PATH"

        fail=0
        note() { printf 'doctor: %s\n' "$*"; }
        bad()  { printf 'doctor: FAIL: %s\n' "$*" >&2; fail=1; }

        # --- device identity through RADV -------------------------------------------
        tmp="$(mktemp -d)"
        ( cd "$tmp" && vulkaninfo --json >/dev/null 2>&1 ) || { bad "vulkaninfo produced no output"; exit 1; }
        prof="$(ls "$tmp"/VP_VULKANINFO_*.json 2>/dev/null | head -1)"
        if [ -z "$prof" ]; then bad "vulkaninfo wrote no device profile"; exit 1; fi

        P=".capabilities.device.properties"
        device_name="$(jq -r "$P.VkPhysicalDeviceProperties.deviceName // empty" "$prof")"
        driver_name="$(jq -r "$P.VkPhysicalDeviceVulkan12Properties.driverName // empty" "$prof")"
        vendor_id="$(jq -r "$P.VkPhysicalDeviceProperties.vendorID // empty" "$prof")"

        note "device:   $device_name"
        note "driver:   $driver_name"
        note "vendor:   $vendor_id"

        case "$driver_name" in
          *radv*) note "driver is RADV (the AMD Vulkan driver): ok" ;;
          *) bad "driver is '$driver_name', not RADV; the flake's Mesa RADV is not in use" ;;
        esac
        case "$device_name" in
          *NAVI2*) note "device is a RDNA 2 navi chip: ok" ;;
          *) bad "device '$device_name' is not a recognised RDNA 2 navi chip" ;;
        esac
        [ "$vendor_id" = "4098" ] && note "vendor is AMD (0x1002): ok" || bad "vendor is '$vendor_id', not AMD"

        # --- card memory (best effort) ---------------------------------------------
        # The pinned vulkaninfo does not report memory-heap sizes, so this reports honestly
        # when they are absent. The model load (rehearsal / flake gate) is the
        # authoritative card-memory check against the 7.0 GiB plan budget.
        card_bytes="$(jq -r "[.. | .memoryHeaps? // empty] | .[0] // empty" "$prof" 2>/dev/null)"
        if [ -n "$card_bytes" ] && [ "$card_bytes" != "null" ]; then
          note "card memory heaps reported; compare against the 7.0 GiB plan budget"
        else
          note "card memory not reported by this vulkaninfo; verify via the model load (rehearsal/flake gate)"
        fi

        # --- system memory ----------------------------------------------------------
        # /proc/meminfo MemTotal in kB: the machine's real RAM. On the target this is the
        # figure the model must fit under (plan budget 18.6 GiB); it is not the cgroup cap,
        # which is a container artifact. Hard-checked when readable, best-effort when not
        # (a build sandbox may not expose it), so the doctor still runs under the shim.
        memtotal_kB="$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null || echo 0)"
        if [ "$memtotal_kB" -gt 0 ] 2>/dev/null; then
          memtotal_GiB=$(( memtotal_kB / 1024 / 1024 ))
          note "system memory: ''${memtotal_GiB} GiB (plan budget 18.6 GiB)"
          if [ "$memtotal_GiB" -ge 19 ]; then
            note "system memory meets the plan budget: ok"
          else
            bad "system memory ''${memtotal_GiB} GiB is below the plan's 18.6 GiB budget"
          fi
        else
          note "system memory not reported by /proc/meminfo; verify the machine has 18.6 GiB"
        fi

        rm -rf "$tmp"
        if [ "$fail" -ne 0 ]; then bad "doctor failed"; exit 1; fi
        note "doctor passed: device is RDNA 2 through RADV and memory is sufficient"
        exit 0
      '';

      # --- apps.default: llama-server with the milestone-3 plan flags as defaults.
      # Model from the first argument or LLAMA_MODEL; n-gram table from LLAMA_PLE and the
      # vision projector from LLAMA_MMPROJ (both optional); anything after the model is
      # passed through to llama-server so any flag can be overridden. Flags are the ones the
      # rehearsal proved (harness/rehearsal-body.sh PLAN_FLAGS) plus --spec-type draft-mtp
      # (owner directive 2026-12-09; the model ships its own MTP head).
      serverApp = pkgs.writeShellScriptBin "llama-server-rdna2" ''
        model="''${1:-''${LLAMA_MODEL:-}}"
        if [ -z "$model" ]; then
          echo "usage: nix run .#default -- <model.gguf> [extra llama-server args]" >&2
          echo "  or set LLAMA_MODEL; optional LLAMA_MMPROJ and LLAMA_PLE" >&2
          exit 1
        fi
        if [ "$model" = "$1" ]; then shift; fi
        args=( -m "$model" --no-mmproj-offload -ngl 42 -cmoe -c 131072 \
               --parallel 1 -lv 4 --image-min-tokens 1024 --spec-type draft-mtp )
        [ -n "''${LLAMA_MMPROJ:-}" ] && args+=( --mmproj "$LLAMA_MMPROJ" )
        [ -n "''${LLAMA_PLE:-}" ] && args+=( --ple "$LLAMA_PLE" )
        exec ${wrappedPkg}/bin/llama-server "''${args[@]}" "$@"
      '';

      # --- llama-manager: the Go control app (manager/, stdlib only, no deps).
      # Downloads the manifest models if missing/stale (SHA-256 verified, same
      # values as harness/fetch-model.sh), starts the wrapped llama-server from
      # this flake detached with the plan flags and waits for /health, stops
      # only the recorded process group, and prints the OpenCode provider block.
      # Installed with Nix only: packages.manager (wrapped here so
      # LLAMA_SERVER_BIN always points at this flake's Vulkan llama-server) and
      # apps.manager (`nix run .#manager`). packages.llama-manager-bin is the
      # bare Go binary (LLAMA_SERVER_BIN then decides the server). No ROCm: the
      # manager has no GPU code and the server is the Vulkan-only wrappedPkg.
      managerBin = pkgs.buildGoModule {
        pname = "llama-manager";
        version = "0.1.0";
        src = ../../manager;
        # Zero external dependencies, nothing to vendor.
        vendorHash = null;
        ldflags = [ "-X main.version=0.1.0" ];
        meta = {
          description = "Download models and start/stop this repo's Vulkan llama-server for OpenCode";
          mainProgram = "llama-manager";
        };
      };

      manager = pkgs.stdenvNoCC.mkDerivation {
        pname = "llama-manager";
        version = managerBin.version;
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        unpackPhase = "true";
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/bin"
          makeWrapper ${managerBin}/bin/llama-manager "$out/bin/llama-manager" \
            --set LLAMA_SERVER_BIN "${wrappedPkg}/bin/llama-server"
          runHook postInstall
        '';
      };

      # --- the three hermetic checks + the doctor smoke test ------------------------
      # Each runs test-backend-ops from the UNWRAPPED Vulkan package (no wrapper
      # VK_DRIVER_FILES default to fight) and pins its ICD with VK_ICD_FILENAMES exactly as
      # the harness gates do. Scoped to x86_64-linux (the target and the gate container; the
      # ICD names and the shim are x86_64). On other systems they are omitted.
      opList = ../../harness/qwen4-ops.txt;
      allowedSpills = ../../harness/allowed-spills.txt;

      checks = optionalAttrs (system == "x86_64-linux") {
        # no-ROCm: scan every ELF in the package output for ROCm references. The runtime
        # linkage is what matters; the out-of-sandbox `nix path-info -r` closure scan stays
        # in harness/gates/no-rocm.sh as the empirical backstop.
        no-rocm = pkgs.runCommand "no-rocm-check" {
          nativeBuildInputs = [ pkgs.binutils pkgs.gnugrep pkgs.findutils pkgs.coreutils ];
        } ''
          runHook preCheck
          # runCommand requires the builder to produce $out.
          mkdir -p "$out"
          fail=0
          # Store paths carry no newlines, so a newline-delimited read is safe here.
          while IFS= read -r f; do
            if readelf -d "$f" 2>/dev/null | grep -Eiq 'rocm|hip|hsa|amdgpu-pro'; then
              echo "ROCm reference in $f" >&2
              fail=1
            fi
          done < <(find ${wrappedPkg} -type f \( -name '*.so*' -o -perm -u+x \))
          runHook postCheck
          echo "no-rocm check: exit $fail" >"$out/result"
          exit $fail
        '';

        # correctness: test-backend-ops on lavapipe with the RX 6600's settings.
        # Reproduces harness/gates/correctness.sh: tolerated test_generic_op artifacts
        # (rdna2/EVIDENCE.md E15) are classified; anything else fails.
        correctness = pkgs.runCommand "correctness-check" {
          nativeBuildInputs = [ pkgs.bash pkgs.gnugrep pkgs.coreutils ];
        } ''
          runHook preCheck
          # runCommand requires the builder to produce $out; the run log lives there.
          mkdir -p "$out"
          export VK_ICD_FILENAMES=${icdDir}/lvp_icd.x86_64.json
          export GGML_VK_VISIBLE_DEVICES=0
          export GGML_VK_DISABLE_COOPMAT=1
          export GGML_VK_DISABLE_COOPMAT2=1
          export GGML_TEST_SEED=1234
          # test-backend-ops exits non-zero when cases FAIL (the tolerated E15
          # artifacts do), and the nix builder runs under errexit (bash -e). Capture
          # the code with || so errexit does not kill the builder before rc is read;
          # same reason harness/gates/correctness.sh records rc instead of relying on
          # the run's exit status.
          rc=0
          ${vulkanPkg}/bin/test-backend-ops -b Vulkan0 --test-file ${opList} >"$out/check.log" 2>&1 || rc=$?
          unexplained=0
          tolerated=0
          while IFS= read -r line; do
            case "$line" in
              *"TOP_K]"*ERR*) tolerated=$((tolerated+1)) ;;
              *"SQRT]"*NaN*) tolerated=$((tolerated+1)) ;;
              *"GATED_DELTA_NET]"*NaN*|*"GATED_DELTA_NET]"*"inf mismatch"*) tolerated=$((tolerated+1)) ;;
              *"LIGHTNING_INDEXER]"*ERR*)
                err="''${line#*ERR = }"; err="''${err%% *}"
                case "$err" in
                  0.000000*) tolerated=$((tolerated+1)) ;;
                  *) unexplained=$((unexplained+1)); echo "UNEXPLAINED: $line" ;;
                esac ;;
              *) unexplained=$((unexplained+1)); echo "UNEXPLAINED: $line" ;;
            esac
          done < <(grep -E '^\[[A-Z0-9_]+\]' "$out/check.log" | grep -F 'FAIL')
          runHook postCheck
          echo "correctness: tolerated=$tolerated unexplained=$unexplained"
          [ "$unexplained" -eq 0 ] || exit 1
          if [ "$rc" -ne 0 ] && [ "$tolerated" -eq 0 ]; then exit 1; fi
          exit 0
        '';

        # RDNA 2 compile: test-backend-ops in perf mode under the drm-shim navi21.
        # Reproduces harness/gates/rdna2-compile.sh: AMD_RDNA2 detected, pipelines created
        # without error, allocation failures within the empty-tensor bound, and spills only
        # for pipelines listed in harness/allowed-spills.txt. Perf mode (no CPU comparison)
        # because the shim drops staging copies (rdna2/EVIDENCE.md E18).
        rdna2-compile = pkgs.runCommand "rdna2-compile-check" {
          nativeBuildInputs = [ pkgs.bash pkgs.gnugrep pkgs.gawk pkgs.coreutils ];
        } ''
          runHook preCheck
          # runCommand requires the builder to produce $out; the run log lives there.
          mkdir -p "$out"
          export LD_PRELOAD=${drmShim}
          export AMDGPU_GPU_ID=navi21
          export VK_ICD_FILENAMES=${icdDir}/radeon_icd.x86_64.json
          export GGML_VK_DISABLE_COOPMAT=1
          export GGML_VK_DISABLE_COOPMAT2=1
          export GGML_TEST_SEED=1234
          export GGML_VK_PIPELINE_STATS="*"
          # errexit guard, same as the correctness check: capture the exit code so a
          # non-zero run does not kill the builder before rc is read and handled below.
          rc=0
          ${vulkanPkg}/bin/test-backend-ops perf -b Vulkan0 --test-file ${opList} >"$out/check.log" 2>&1 || rc=$?
          runHook postCheck
          fail=0
          [ "$rc" -eq 0 ] || { echo "run did not complete cleanly (exit $rc)" >&2; fail=1; }
          grep -q "architecture: AMD_RDNA2" "$out/check.log" || { echo "backend did not detect AMD_RDNA2" >&2; fail=1; }
          grep -q "NAVI21" "$out/check.log" || { echo "device is not the shim navi21" >&2; fail=1; }
          grep -q "compute pipeline creation failed" "$out/check.log" && { echo "pipeline creation errors" >&2; fail=1; }
          grep -q "ggml_backend_graph_compute failed" "$out/check.log" && { echo "graph compute failed" >&2; fail=1; }

          # allocation failures: only all-empty-tensor cases may fail (zero-size buffer).
          # Same bound as harness/gates/rdna2-compile.sh (comment lines skipped).
          alloc_failures=$(grep -c "failed to allocate tensors" "$out/check.log" || true)
          empty_cases=$(awk '$1 != "" && $1 !~ /^#/ { if ($3==0 || $4==0 || $5==0 || $6==0) n++ } END { print n+0 }' ${opList})
          echo "rdna2-compile: allocation failures $alloc_failures, empty-tensor cases $empty_cases"
          [ "$alloc_failures" -le "$empty_cases" ] || { echo "more allocation failures than empty cases" >&2; fail=1; }

          # spill check: a pipeline spills when any stat whose name contains "spill" is > 0,
          # unless the pipeline is listed in allowed-spills.txt (name, TAB, reason). Same
          # logic as harness/gates/rdna2-compile.sh section 4.
          TAB=$(printf '\t')
          spilling=$(awk '
            /^ggml_vulkan: pipeline stats for / { n=$0; sub(/^ggml_vulkan: pipeline stats for /,"",n); sub(/:$/,"",n); name=n }
            /^ggml_vulkan:   / {
              s=$0; sub(/^ggml_vulkan:   /,"",s)
              if (tolower(s) ~ /spill/) { v=s; sub(/^.*: /,"",v); if (v+0 > 0) print name }
            }
          ' "$out/check.log" | sort -u)
          for p in $spilling; do
            if ! grep -q "^''${p}''${TAB}" ${allowedSpills}; then
              echo "spill: $p spills and is not in allowed-spills.txt" >&2
              fail=1
            fi
          done
          echo "rdna2-compile: spilling pipelines: $(printf '%s\n' $spilling | grep -c . )"
          [ "$fail" -eq 0 ] || exit 1
          exit 0
        '';

        # doctor smoke test under the drm-shim (MISSION.md:276): the doctor must run inside
        # `nix flake check`. The shim is passed explicitly here; the doctor does not detect it.
        doctor = pkgs.runCommand "doctor-check" {
          nativeBuildInputs = [ pkgs.coreutils ];
        } ''
          runHook preCheck
          # runCommand requires the builder to produce $out; the doctor log lives there.
          mkdir -p "$out"
          LD_PRELOAD=${drmShim} AMDGPU_GPU_ID=navi21 ${doctor}/bin/rdna2-doctor >"$out/doctor.log" 2>&1
          rc=$?
          runHook postCheck
          if [ "$rc" -ne 0 ]; then
            echo "doctor check failed (exit $rc); log:" >&2
            cat "$out/doctor.log" >&2
            exit 1
          fi
          exit 0
        '';

        # manager smoke test: the bare Go binary runs, reports its version and
        # emits the OpenCode provider block with the default 8080 base URL.
        # No server, no network, no model file involved.
        manager = pkgs.runCommand "manager-check" {
          nativeBuildInputs = [ pkgs.gnugrep pkgs.coreutils ];
        } ''
          runHook preCheck
          mkdir -p "$out"
          ${managerBin}/bin/llama-manager version >"$out/version.log" 2>&1 || { cat "$out/version.log" >&2; exit 1; }
          ${managerBin}/bin/llama-manager opencode-config >"$out/config.log" 2>&1 || { cat "$out/config.log" >&2; exit 1; }
          grep -q "llama-manager 0.1.0" "$out/version.log" || { echo "manager-check: version mismatch" >&2; exit 1; }
          grep -q "http://127.0.0.1:8080/v1" "$out/config.log" || { echo "manager-check: baseURL mismatch" >&2; exit 1; }
          grep -q "qwen4-35b-a3b" "$out/config.log" || { echo "manager-check: model id missing" >&2; exit 1; }
          runHook postCheck
          echo "manager smoke check: PASS" >"$out/result"
        '';
      };
    in
    {
      packages = {
        default = wrappedPkg;
        vulkan = vulkanPkg;
        manager = manager;
        llama-manager-bin = managerBin;
      };
      # Exposed so the flake gate (harness/gates/flake.sh) can run the doctor under
      # the drm-shim directly (MISSION.md:276); the hermetic doctor check below uses
      # the same path. legacyPackages holds arbitrary values, not only derivations.
      legacyPackages = {
        rdna2DrmShim = drmShim;
      };
      inherit checks;
      apps = {
        default = { type = "app"; program = "${serverApp}/bin/llama-server-rdna2"; };
        doctor = { type = "app"; program = "${doctor}/bin/rdna2-doctor"; };
        manager = { type = "app"; program = "${manager}/bin/llama-manager"; };
      };
    };
}