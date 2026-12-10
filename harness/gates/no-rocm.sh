#!/usr/bin/env bash
# Gate 1: no-ROCm gate (MISSION.md section 3).
#
# Passes when the flake's runtime closure (nix path-info -r on packages.default)
# contains no path matching rocm|hip|hsa|amdgpu-pro. The hermetic in-sandbox scan of
# the package output's ELF files is the flake check's no-rocm check
# (.devops/nix/rdna2.nix); this gate is the empirical backstop over the full
# transitive closure. Runs in the x570 gate container (nixos/nix) and the Medion box.
# Gate on exit codes, never on a pipe (MISSION.md:83).
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNDIR="$ROOT/rdna2/gate-runs"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOG="$RUNDIR/no-rocm-$STAMP.log"
mkdir -p "$RUNDIR"

export NIX_CONFIG="experimental-features = nix-command flakes"
cd "$ROOT"

if ! command -v nix >/dev/null 2>&1; then
  echo "no-ROCm gate: FAIL — nix not found" >&2
  exit 1
fi

# Build packages.default, then take the built output path from the result symlink the
# build creates. nix path-info -r can only list a path that is in the store, and
# nix eval --raw can return a path that has not been built (or drifts between runs);
# readlink of the freshly built result is the one path guaranteed to exist.
if ! nix build --max-jobs "${NIX_MAX_JOBS:-6}" .#default >"$LOG.build" 2>&1; then
  echo "no-ROCm gate: FAIL — nix build .#default exited $?; tail of $LOG.build:" >&2
  tail -n 10 "$LOG.build" >&2
  exit 1
fi
out="$(readlink -f "$ROOT/result")"
if [ -z "$out" ] || [ ! -e "$out" ]; then
  echo "no-ROCm gate: FAIL — result symlink missing or dangling after build" >&2
  exit 1
fi
if ! nix path-info -r "$out" >"$LOG" 2>&1; then
  echo "no-ROCm gate: FAIL — nix path-info -r exited $?; tail of $LOG:" >&2
  tail -n 10 "$LOG" >&2
  exit 1
fi

if grep -Eiq 'rocm|hip|hsa|amdgpu-pro' "$LOG"; then
  echo "no-ROCm gate: FAIL — ROCm-family path in the closure:" >&2
  grep -Ei 'rocm|hip|hsa|amdgpu-pro' "$LOG" >&2
  exit 1
fi

echo "no-ROCm gate: PASS — $(wc -l <"$LOG") closure paths, none matching rocm|hip|hsa|amdgpu-pro"
exit 0