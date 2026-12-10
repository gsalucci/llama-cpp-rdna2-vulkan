#!/usr/bin/env bash
# Gate 7: flake gate (MISSION.md section 3, milestone 7).
#
# Passes when:
#   1. `nix flake check` passes — it builds the hermetic no-ROCm, correctness and
#      RDNA 2 compile checks and runs the doctor under the drm-shim (MISSION.md:276);
#   2. `nix build .#default` yields llama-server, llama-cli and llama-bench, each
#      wrapped to the flake's own Mesa RADV: the wrapper carries VK_DRIVER_FILES at
#      the flake's radeon ICD, the ICD file exists, and it is the RADV manifest;
#   3. apps.doctor runs under the drm-shim (LD_PRELOAD, AMDGPU_GPU_ID=navi21) and
#      exits 0.
#
# Runs wherever nix is available: the x570 gate container (nixos/nix) and the Medion
# box. The nixos/nix image ships nix-command/flakes disabled, so the gate enables them
# through NIX_CONFIG. Gate on exit codes, never on a pipe (MISSION.md:83).
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNDIR="$ROOT/rdna2/gate-runs"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOGDIR="$RUNDIR/$STAMP-flake"
mkdir -p "$LOGDIR"

export NIX_CONFIG="experimental-features = nix-command flakes"
cd "$ROOT"

fail=0
note() { printf 'flake gate: %s\n' "$*"; }
bad()  { printf 'flake gate: FAIL: %s\n' "$*" >&2; fail=1; }

# --- 1. nix flake check --------------------------------------------------------
note "nix flake check (builds the hermetic checks; doctor under the drm-shim)"
if nix flake check --max-jobs "${NIX_MAX_JOBS:-6}" --print-build-logs >"$LOGDIR/flake-check.log" 2>&1; then
  note "nix flake check: PASS"
else
  bad "nix flake check exited $?; tail of $LOGDIR/flake-check.log:"
  tail -n 20 "$LOGDIR/flake-check.log" >&2
fi

# --- 2. nix build .#default: three binaries, wrapped to the flake's Mesa RADV ---
note "nix build .#default"
if nix build --max-jobs "${NIX_MAX_JOBS:-6}" .#default >"$LOGDIR/build-default.log" 2>&1; then
  note "nix build .#default: PASS"
else
  bad "nix build .#default exited $?; tail of $LOGDIR/build-default.log:"
  tail -n 20 "$LOGDIR/build-default.log" >&2
fi

for b in llama-server llama-cli llama-bench; do
  w="$ROOT/result/bin/$b"
  if [ ! -x "$w" ]; then
    bad "result/bin/$b missing or not executable"
    continue
  fi
  # makeBinaryWrapper produces an ELF wrapper (not a shell script); grep must treat
  # it as text (-a) or it suppresses output on the binary.
  if ! grep -aq "VK_DRIVER_FILES" "$w"; then
    bad "$w carries no VK_DRIVER_FILES; not wrapped to the flake's Mesa RADV"
    continue
  fi
  # The wrapper names the ICD it forces; extract it (store paths carry no spaces;
  # strip a trailing quote if the wrapper quotes it) and require it to exist.
  icd=""
  while read -r tok; do
    tok="${tok%\'}"
    tok="${tok%\"}"
    case "$tok" in
      *icd.d/*.json) icd="$tok"; break ;;
    esac
  done < <(grep -ao '/nix/store/[^[:space:]]*\.json' "$w")
  if [ -z "$icd" ]; then
    bad "$w names no ICD manifest path"
  elif [ ! -f "$icd" ]; then
    bad "$w names ICD $icd, which does not exist"
  else
    case "$(basename "$icd")" in
      *radeon*|*radv*) note "$w wrapped: VK_DRIVER_FILES=$icd (RADV manifest)" ;;
      *) bad "$w forces $icd, which is not the RADV manifest" ;;
    esac
  fi
done

# --- 3. apps.doctor under the drm-shim ------------------------------------------
# The shim path is exposed by the flake (legacyPackages.rdna2DrmShim); the doctor app
# sets VK_DRIVER_FILES to the flake's radeon ICD itself. Under the shim the device is
# navi21 (RDNA 2), so the doctor must exit 0 (MISSION.md:276).
shim="$(nix eval --raw .#legacyPackages.x86_64-linux.rdna2DrmShim 2>/dev/null || true)"
if [ -z "$shim" ] || [ ! -f "$shim" ]; then
  bad "doctor shim path not available from the flake (legacyPackages.rdna2DrmShim)"
else
  note "apps.doctor under the drm-shim ($shim)"
  if LD_PRELOAD="$shim" AMDGPU_GPU_ID=navi21 nix run .#doctor >"$LOGDIR/doctor.log" 2>&1; then
    note "apps.doctor under the drm-shim: PASS"
  else
    bad "apps.doctor under the drm-shim exited $?; tail of $LOGDIR/doctor.log:"
    tail -n 20 "$LOGDIR/doctor.log" >&2
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "flake gate: FAIL" >&2
  exit 1
fi
echo "flake gate: PASS — nix flake check green, .#default builds llama-server/llama-cli/llama-bench wrapped to the flake's Mesa RADV, doctor runs under the drm-shim"
exit 0