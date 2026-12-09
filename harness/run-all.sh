#!/usr/bin/env bash
# harness/run-all.sh — runs all acceptance gates in order, stops at first failure.
# Usage: harness/run-all.sh [gate-name]   (optional: run a single gate)
# Gate definitions: MISSION.md section 3. Gate scripts: harness/gates/<name>.sh
set -u
cd "$(dirname "$0")/.."
ROOT="$PWD"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
RUNDIR="$ROOT/rdna2/gate-runs/$STAMP"
mkdir -p "$RUNDIR"

GATES=(
  no-rocm
  correctness
  rdna2-compile
  memory-plan
  speed-projection
  rehearsal
  flake
)

if [ $# -ge 1 ]; then
  case "$1" in no-rocm|correctness|rdna2-compile|memory-plan|speed-projection|rehearsal|flake) GATES=("$1") ;;
  *) echo "unknown gate: $1" >&2; exit 2 ;; esac
fi

fail=0
for g in "${GATES[@]}"; do
  script="$ROOT/harness/gates/$g.sh"
  log="$RUNDIR/$g.log"
  echo "== GATE $g ==" | tee -a "$RUNDIR/summary.txt"
  if [ ! -x "$script" ] && [ ! -f "$script" ]; then
    echo "  FAIL: missing gate script $script" | tee -a "$RUNDIR/summary.txt" "$log"
    fail=1; break
  fi
  if bash "$script" >"$log" 2>&1; then
    echo "  PASS ($log)" | tee -a "$RUNDIR/summary.txt"
  else
    rc=$?
    echo "  FAIL (exit $rc) — $log" | tee -a "$RUNDIR/summary.txt"
    echo "  ---- last lines of $log ----"
    tail -n 8 "$log"
    fail=1
    break
  fi
done

if [ $fail -eq 0 ]; then
  echo "ALL GATES PASS" | tee -a "$RUNDIR/summary.txt"
else
  echo "RUN FAILED at first failing gate; logs in $RUNDIR"
fi
exit $fail