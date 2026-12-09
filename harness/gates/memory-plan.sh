#!/usr/bin/env bash
# Gate 4: memory plan gate (MISSION.md section 3, milestone 3). Runs on x570 —
# the calculator reads GGUF headers only; no model run, no container.
#
# Passes when harness/memplan.ts (GGUF header parser plus a memory model that
# mirrors this fork's code, source lines cited in the file) shows:
#   - the self-test passing: a synthetic hand-computed case, ggml row sizes, and
#     the MISSION.md:207-210 first estimate (25,600 bytes per token, 3.36 GB at
#     f16, 2.10 GB with q8_0 keys and values), checked against the real header;
#   - the plan for the chosen build (IQ3_XXS), 131,072 tokens of context, the
#     vision projector in system memory (--no-mmproj-offload) and the chosen
#     offload split fits: card memory <= 7.0 GiB, process system memory <= 18.6 GiB
#     (owner target 2026-12-09: 20 GB decimal, tightened from the mission's 24 GiB).
# Writes the plan document to rdna2/memplan.md.
#
# Compute buffers are not part of this gate: MISSION.md:200-201 takes them from
# llama.cpp's own buffer-size logs, measured in milestone 5. The plan reserves
# headroom for them; milestones 4 and 6 re-validate with measured numbers.
#
# Inputs: model directory from MEMPLAN_DIR (default ~/Sources/Strata-data-qwen4/gguf),
# node from NODE (default node on PATH). Log: rdna2/gate-runs/memory-plan.log.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNDIR="$ROOT/rdna2/gate-runs"
LOG="$RUNDIR/memory-plan.log"
PLAN_MD="$ROOT/rdna2/memplan.md"
MODEL_DIR="${MEMPLAN_DIR:-$HOME/Sources/Strata-data-qwen4/gguf}"
mkdir -p "$RUNDIR"

NODE="${NODE:-node}"
if ! command -v "$NODE" >/dev/null 2>&1; then
  echo "memory plan gate: FAIL — node not found (set NODE=/path/to/node)" >&2
  exit 1
fi
if [ ! -d "$MODEL_DIR" ]; then
  echo "memory plan gate: FAIL — model directory not found: $MODEL_DIR (set MEMPLAN_DIR)" >&2
  exit 1
fi

"$NODE" "$ROOT/harness/memplan.ts" --dir "$MODEL_DIR" --md "$PLAN_MD" >"$LOG" 2>&1
rc=$?
cat "$LOG"

fail=0
if [ "$rc" -ne 0 ]; then
  echo "  FAIL: memplan exited $rc (self-test failure, missing input, or plan over budget)" >&2
  fail=1
fi
for marker in "self-test: PASS" "FITS"; do
  if ! grep -q "$marker" "$LOG"; then
    echo "  FAIL: log missing '$marker'" >&2
    fail=1
  fi
done
if [ ! -s "$PLAN_MD" ]; then
  echo "  FAIL: rdna2/memplan.md not written" >&2
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "memory plan gate: FAIL" >&2
  exit 1
fi
echo "memory plan gate: PASS — self-test matches the MISSION.md estimate; plan fits card 7.0 GiB and system 18.6 GiB (owner target 20 GB decimal); document at rdna2/memplan.md"
exit 0