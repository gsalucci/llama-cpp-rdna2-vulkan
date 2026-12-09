#!/usr/bin/env bash
# Gate 2: correctness gate (MISSION.md section 3, milestone 1).
#
# Runs the fork's test-backend-ops on lavapipe (llvmpipe) over the exact list of
# operations, types and shapes the Qwen 4 graph uses (harness/qwen4-ops.txt), with
# the settings the RX 6600 would get:
#   GGML_VK_DISABLE_COOPMAT=1 GGML_VK_DISABLE_COOPMAT2=1  (RX 6600 has neither
#     matrix-multiply extension)
#   GGML_VK_VISIBLE_DEVICES=0  (llvmpipe reports PHYSICAL_DEVICE_TYPE_CPU, which the
#     default ggml-vulkan device filter rejects; see STATE.md key finding)
#   GGML_TEST_SEED  (fixed seed -> reproducible random test inputs; fork change)
#
# Runs in the minimal nixos/nix gate container: only grep + bash built-ins are
# available (no sed/awk), so classification uses pattern matching only.
#
# MISSION.md milestone 1: "Every failure is a bug to fix in the fork or a test to
# explain in the evidence log." The tolerated failure classes are test_generic_op
# artifacts — the operations themselves are correct (built-in per-op tests pass;
# rdna2/EVIDENCE.md E14/E15):
#   SQRT + NaN           random inputs in [-1,1] -> sqrt(negative)=NaN on BOTH
#                        backends; the strict NaN comparator flags it. Not a bug.
#   TOP_K + ERR          TOP_K is a selection op; output order is unspecified (CPU
#                        comment "order is not important"; built-in test compares
#                        sets). File cases are k=n (full selection): index SETS match,
#                        only order differs.
#   GATED_DELTA_NET + (NaN|inf mismatch)  512 recurrent steps of random [-1,1]
#                        inputs overflow f32 (both backends diverge); the 129-step
#                        case passes; real activations are normalized. Built-in passes.
#   LIGHTNING_INDEXER + ERR < 1e-6  the op's own test declares max_nmse_err=1e-6
#                        (f16 inputs); the generic file test uses 1e-7. Observed
#                        errors (~2e-7) are within the op's own tolerance.
# MUL_MAT and any other op are NOT tolerated: a MUL_MAT failure fails the gate.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNDIR="$ROOT/rdna2/gate-runs"
LOG="$RUNDIR/correctness.log"
mkdir -p "$RUNDIR"

# --- locate inputs -----------------------------------------------------------
ICD="${VK_ICD:-$ROOT/result/share/vulkan/icd.d/lvp_icd.x86_64.json}"
OPS="$ROOT/harness/qwen4-ops.txt"
SEED="${GGML_TEST_SEED:-1234}"

# test-backend-ops from the extracted Vulkan closure. Prefer the recorded path
# (harness/store/closure-path.txt, written when the closure was extracted); else search.
BO="${LLAMA_TEST_BACKEND_OPS:-}"
if [ -z "$BO" ] && [ -f "$ROOT/harness/store/closure-path.txt" ]; then
  BO="$(cat "$ROOT/harness/store/closure-path.txt")"
fi
if [ -z "$BO" ]; then
  BO="$(ls -d /nix/store/*-llama-cpp-vulkan-*/bin/test-backend-ops 2>/dev/null | sort | tail -1)"
fi

if [ -z "$BO" ] || [ ! -x "$BO" ]; then
  echo "correctness gate: test-backend-ops not found. Set LLAMA_TEST_BACKEND_OPS or" >&2
  echo "  extract the Vulkan closure and write harness/store/closure-path.txt." >&2
  exit 1
fi
if [ ! -f "$ICD" ]; then
  echo "correctness gate: lavapipe ICD not found at $ICD (build harness/build-testdeps.nix)." >&2
  exit 1
fi
if [ ! -f "$OPS" ]; then
  echo "correctness gate: op list $OPS missing (milestone 1 export)." >&2
  exit 1
fi

# --- run ---------------------------------------------------------------------
echo "correctness gate: binary  = $BO"
echo "correctness gate: ICD     = $ICD"
echo "correctness gate: ops     = $OPS"
echo "correctness gate: seed    = $SEED (GGML_TEST_SEED, reproducible inputs)"
VK_ICD_FILENAMES="$ICD" \
GGML_VK_VISIBLE_DEVICES=0 \
GGML_VK_DISABLE_COOPMAT=1 \
GGML_VK_DISABLE_COOPMAT2=1 \
GGML_TEST_SEED="$SEED" \
"$BO" -b Vulkan0 --test-file "$OPS" >"$LOG" 2>&1
rc=$?
echo "correctness gate: test-backend-ops exit $rc (log: $LOG)"

# --- classify per-case failures ---------------------------------------------
# Only lines beginning "[OP]" are per-case result markers. Summary lines
# ("Backend Vulkan0: FAIL", bare "FAIL") are ignored; they reflect the same cases.
# Match on the raw line (op name / ERR / NaN precede any trailing ANSI codes).
# Pure bash + grep (no sed/awk in the minimal container).
unexplained=0
tolerated=0
while IFS= read -r line; do
  case "$line" in
    *"TOP_K]"*ERR*)
      echo "  tolerated (TOP_K selection-order artifact, E15): ${line:0:110}"
      tolerated=$((tolerated+1)) ;;
    *"SQRT]"*NaN*)
      echo "  tolerated (SQRT NaN artifact, E15): ${line:0:110}"
      tolerated=$((tolerated+1)) ;;
    *"GATED_DELTA_NET]"*NaN*|*"GATED_DELTA_NET]"*"inf mismatch"*)
      echo "  tolerated (GATED_DELTA_NET overflow artifact, E15): ${line:0:110}"
      tolerated=$((tolerated+1)) ;;
    *"LIGHTNING_INDEXER]"*ERR*)
      # Extract "ERR = <value>"; tolerate only when < 1e-6 (printed "0.000000...").
      err="${line#*ERR = }"; err="${err%% *}"
      case "$err" in
        0.000000*)  # strictly < 1e-6 (op's own tolerance, E15)
          echo "  tolerated (LIGHTNING_INDEXER f16-tolerance artifact, ERR=$err < 1e-6, E15): ${line:0:110}"
          tolerated=$((tolerated+1)) ;;
        *)
          echo "  UNEXPLAINED (LIGHTNING_INDEXER ERR=$err exceeds op tolerance 1e-6): ${line:0:110}"
          unexplained=$((unexplained+1)) ;;
      esac ;;
    *)
      echo "  UNEXPLAINED failure: ${line:0:150}"
      unexplained=$((unexplained+1)) ;;
  esac
done < <(grep -E '^\[[A-Z0-9_]+\]' "$LOG" | grep -F 'FAIL')

echo "correctness gate: tolerated=$tolerated unexplained=$unexplained"
if [ "$unexplained" -ne 0 ]; then
  echo "correctness gate: FAIL — unexplained operation failures (fix in fork or explain in EVIDENCE)." >&2
  exit 1
fi
if [ "$rc" -ne 0 ] && [ "$tolerated" -eq 0 ]; then
  echo "correctness gate: FAIL — test-backend-ops exited $rc with no classified failures." >&2
  exit 1
fi
echo "correctness gate: PASS — every Qwen 4 graph op/type/shape runs on the Vulkan backend;"
echo "  the $tolerated tolerated cases are test_generic_op artifacts explained in rdna2/EVIDENCE.md (E15)."
exit 0