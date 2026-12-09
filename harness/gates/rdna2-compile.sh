#!/usr/bin/env bash
# Gate 3: RDNA 2 compile gate (MISSION.md section 3, milestone 2).
#
# Passes when, under the amdgpu drm-shim (LD_PRELOAD libamdgpu_noop_drm_shim.so,
# AMDGPU_GPU_ID=navi21):
#   - the fork's Vulkan backend detects AMD_RDNA2 on the RADV navi21 device,
#   - every pipeline is created without error (no "compute pipeline creation failed"),
#   - no pipeline spills registers to memory unless listed in harness/allowed-spills.txt
#     with a reason,
# and records harness/rdna2-pipelines.tsv (per-pipeline statistics the fork prints
# via GGML_VK_PIPELINE_STATS, from VK_KHR_pipeline_executable_properties).
#
# The shim makes every submission a no-op AND drops the staging copies that carry
# tensor data to/from device buffers, so test-mode output comparisons FAIL here by
# design — and the CPU comparison backend segfaults on garbage expert ids in the
# row-map MUL_MAT_ID cases (rdna2/EVIDENCE.md E16). The gate therefore runs the file
# in PERF mode: same graph, same pipeline compilation, single backend, no CPU
# comparison. Numeric correctness is the correctness gate's job (lavapipe).
# This gate reads device detection, pipeline creation and the stats, not comparisons.
#
# Known artifact: all-empty-tensor cases (every ne dimension 0) need a zero-size
# buffer, which the shim rejects ("failed to allocate tensors"); their pipelines are
# covered by sibling non-empty cases. The gate fails if more cases fail allocation
# than the file has empty-tensor cases.
#
# Runs in the rdna2-gate container (nixos/nix: bash + grep only, no sed/awk).
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNDIR="$ROOT/rdna2/gate-runs"
LOG="$RUNDIR/rdna2-compile.log"
TSV="$ROOT/harness/rdna2-pipelines.tsv"
PROFILE="$ROOT/harness/navi21-profile.json"
ALLOWED="$ROOT/harness/allowed-spills.txt"
mkdir -p "$RUNDIR"

# --- locate inputs -----------------------------------------------------------
MESA="$(cat "$ROOT/harness/store/m2-path.txt" 2>/dev/null)"
SHIM="$MESA/lib/libamdgpu_noop_drm_shim.so"
RADV_ICD="$MESA/share/vulkan/icd.d/radeon_icd.x86_64.json"
VULKANINFO="$ROOT/result/bin/vulkaninfo"
OPS="$ROOT/harness/qwen4-ops.txt"

BO="${LLAMA_TEST_BACKEND_OPS:-}"
if [ -z "$BO" ] && [ -f "$ROOT/harness/store/closure-path.txt" ]; then
  BO="$(cat "$ROOT/harness/store/closure-path.txt")"
fi

for f in "$SHIM" "$RADV_ICD" "$VULKANINFO" "$OPS" "$BO"; do
  if [ ! -e "$f" ]; then
    echo "rdna2-compile gate: missing input: $f" >&2
    exit 1
  fi
done
if [ ! -x "$BO" ]; then
  echo "rdna2-compile gate: test-backend-ops not executable: $BO" >&2
  exit 1
fi

echo "rdna2-compile gate: mesa   = $MESA"
echo "rdna2-compile gate: binary = $BO"

# --- 1. device profile under the shim ----------------------------------------
# vulkaninfo --json writes VP_VULKANINFO_<device>_<driver>.json into the cwd.
( cd "$ROOT" && \
  LD_PRELOAD="$SHIM" AMDGPU_GPU_ID=navi21 VK_ICD_FILENAMES="$RADV_ICD" \
  "$VULKANINFO" --json >"$RUNDIR/vulkaninfo.stdout" 2>"$RUNDIR/vulkaninfo.stderr" )
GEN="$(ls "$ROOT"/VP_VULKANINFO_*.json 2>/dev/null | head -1)"
if [ -n "$GEN" ]; then
  mv "$GEN" "$PROFILE"
fi
if [ ! -f "$PROFILE" ]; then
  echo "rdna2-compile gate: FAIL — vulkaninfo produced no device profile" >&2
  exit 1
fi
if ! grep -q "RADV NAVI21" "$PROFILE"; then
  echo "rdna2-compile gate: FAIL — profile is not the shim navi21 device" >&2
  exit 1
fi
echo "rdna2-compile gate: profile written: $PROFILE"

# --- 2. backend run under the shim -------------------------------------------
# Perf mode: every case's graph is computed on the Vulkan backend alone (warmup
# run compiles all its pipelines); no CPU comparison, so the garbage-data segfault
# below cannot trigger. GGML_VK_PIPELINE_STATS="*" prints stats for every pipeline
# (fork change); the same env var makes the backend print the detected architecture.
LD_PRELOAD="$SHIM" AMDGPU_GPU_ID=navi21 VK_ICD_FILENAMES="$RADV_ICD" \
GGML_VK_DISABLE_COOPMAT=1 GGML_VK_DISABLE_COOPMAT2=1 \
GGML_TEST_SEED=1234 GGML_VK_PIPELINE_STATS="*" \
"$BO" perf -b Vulkan0 --test-file "$OPS" >"$LOG" 2>&1
rc=$?
echo "rdna2-compile gate: test-backend-ops exit $rc (log: $LOG)"

fail=0
if [ "$rc" -ne 0 ]; then
  echo "  FAIL: the run did not complete cleanly (exit $rc: crash or abort)" >&2
  fail=1
fi
if ! grep -q "architecture: AMD_RDNA2" "$LOG"; then
  echo "  FAIL: backend did not detect AMD_RDNA2" >&2
  fail=1
fi
if ! grep -q "NAVI21" "$LOG"; then
  echo "  FAIL: the device used is not the shim navi21" >&2
  fail=1
fi
if grep -q "compute pipeline creation failed" "$LOG"; then
  echo "  FAIL: pipeline creation errors in log" >&2
  grep -m3 "compute pipeline creation failed" "$LOG" >&2
  fail=1
fi
if grep -q "ggml_backend_graph_compute failed" "$LOG"; then
  echo "  FAIL: a case's graph compute failed" >&2
  grep -m3 "ggml_backend_graph_compute failed" "$LOG" >&2
  fail=1
fi

# Allocation failures: only the all-empty-tensor cases may fail (zero-size buffer,
# rejected by the shim). More failures than empty cases = a real problem.
alloc_failures=$(grep -c "failed to allocate tensors" "$LOG" || true)
empty_cases=0
while read -r c_op c_type c_n0 c_n1 c_n2 c_n3 _rest; do
  case "$c_op" in ''|'#'*) continue ;; esac
  if [ "$c_n0" -eq 0 ] 2>/dev/null || [ "$c_n1" -eq 0 ] 2>/dev/null \
  || [ "$c_n2" -eq 0 ] 2>/dev/null || [ "$c_n3" -eq 0 ] 2>/dev/null; then
    empty_cases=$((empty_cases+1))
  fi
done < "$OPS"
echo "rdna2-compile gate: allocation failures: $alloc_failures (empty-tensor cases in file: $empty_cases)"
if [ "$alloc_failures" -gt "$empty_cases" ]; then
  echo "  FAIL: more allocation failures than empty-tensor cases" >&2
  fail=1
fi

# --- 3. per-pipeline stats -> harness/rdna2-pipelines.tsv ---------------------
# Log lines (fork, ggml-vulkan.cpp):
#   ggml_vulkan: pipeline stats for <name>:
#   ggml_vulkan:   <stat name>: <value>
# Pass 1 collects stat names in first-seen order; pass 2 writes the wide table.
stat_names=()
declare -A seen_stat
while IFS= read -r line; do
  case "$line" in
    "ggml_vulkan:   "*)
      rest="${line#ggml_vulkan:   }"
      sname="${rest%%:*}"
      if [ -z "${seen_stat[$sname]:-}" ]; then
        seen_stat[$sname]=1
        stat_names+=("$sname")
      fi
      ;;
  esac
done < "$LOG"

if [ "${#stat_names[@]}" -eq 0 ]; then
  echo "  FAIL: no pipeline stats were printed" >&2
  fail=1
fi

{
  printf 'pipeline'
  for s in "${stat_names[@]}"; do printf '\t%s' "$s"; done
  printf '\n'
} > "$TSV"

pipelines=0
declare -A rec
cur=""
while IFS= read -r line; do
  case "$line" in
    "ggml_vulkan: pipeline stats for "*)
      # flush previous record
      if [ -n "$cur" ]; then
        pipelines=$((pipelines+1))
        printf '%s' "$cur" >> "$TSV"
        for s in "${stat_names[@]}"; do
          printf '\t%s' "${rec[$s]:-}" >> "$TSV"
        done
        printf '\n' >> "$TSV"
        for k in "${!rec[@]}"; do unset "rec[$k]"; done
      fi
      cur="${line#ggml_vulkan: pipeline stats for }"
      cur="${cur%:}"
      ;;
    "ggml_vulkan:   "*)
      rest="${line#ggml_vulkan:   }"
      sname="${rest%%:*}"
      sval="${rest#*: }"
      rec[$sname]="$sval"
      ;;
  esac
done < "$LOG"
if [ -n "$cur" ]; then
  pipelines=$((pipelines+1))
  printf '%s' "$cur" >> "$TSV"
  for s in "${stat_names[@]}"; do printf '\t%s' "${rec[$s]:-}" >> "$TSV"; done
  printf '\n' >> "$TSV"
fi

echo "rdna2-compile gate: pipelines recorded: $pipelines -> $TSV"
if [ "$pipelines" -eq 0 ]; then
  echo "  FAIL: zero pipelines recorded" >&2
  fail=1
fi

# --- 4. spill check ----------------------------------------------------------
# A pipeline spills when any stat whose name contains "spill" is > 0, unless the
# pipeline is listed in harness/allowed-spills.txt (name, then a tab, then reason).
TAB=$(printf '\t')
spilling=0
allowed_spilling=0
if [ -f "$ALLOWED" ]; then
  while IFS= read -r row; do
    [ -z "$row" ] && continue
    pipeline="${row%%$TAB*}"
    IFS="$TAB" read -r -a cols <<< "$row"
    for ((i=0; i<${#stat_names[@]}; i++)); do
      low="${stat_names[$i],,}"
      case "$low" in
        *spill*)
          v="${cols[$((i+1))]:-}"
          case "$v" in
            ''|*[!0-9]*) ;;
            *)
              if [ "$v" -gt 0 ]; then
                spilling=$((spilling+1))
                if ! grep -q "^${pipeline}${TAB}" "$ALLOWED"; then
                  echo "  FAIL: ${pipeline} spills (${stat_names[$i]}=$v) and is not in allowed-spills.txt" >&2
                  fail=1
                else
                  allowed_spilling=$((allowed_spilling+1))
                fi
              fi
              ;;
          esac
          ;;
      esac
    done
  done < "$TSV"
fi
echo "rdna2-compile gate: spilling pipelines: $spilling (allowed: $allowed_spilling)"

if [ "$fail" -ne 0 ]; then
  echo "rdna2-compile gate: FAIL" >&2
  exit 1
fi
echo "rdna2-compile gate: PASS — AMD_RDNA2 detected on drm-shim navi21, $pipelines pipelines created without error,"
echo "  spills within harness/allowed-spills.txt; stats recorded in harness/rdna2-pipelines.tsv."
exit 0