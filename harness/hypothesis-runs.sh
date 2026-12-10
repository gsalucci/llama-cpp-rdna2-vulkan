#!/usr/bin/env bash
# harness/hypothesis-runs.sh — runs INSIDE the Medion box (synced with the repo).
# Milestone 6 (MISSION.md:231-263): test the card-side hypotheses by measuring generation speed
# with each environment flag set, against a plain baseline. These are Medion numbers (RTX 2080),
# NOT RX 6600 numbers. The plain configuration (no --spec-type) is used for every run so the
# multi-token-prediction draft does not confound the comparison; the shipping configuration adds
# --spec-type draft-mtp on top (E30).
#
# Hypotheses (MISSION.md:235-243):
#   - GGML_VK_DISABLE_MMVQ / GGML_VK_FORCE_MMVQ: the integer dot-product vs float matmul path for
#     the i-quant types this build uses (ggml-vulkan.cpp:5973-5975).
#   - GGML_VK_DISABLE_FUSION: the effect of the backend's op fusion (ggml-vulkan.cpp:5961).
# A hypothesis with no measurable effect on generation speed is a finding, not a change: the
# generation bottleneck is the processor-side expert compute (-cmoe, E30), so a card-side flag is
# not expected to move it. These runs measure that, they do not assume it.
#
# Reuses the speed baseline's proven setup (closure extraction, Vulkan runtime, server lifecycle,
# the frozen reference-text prompt). Writes per-run timing and a summary table under
# /job/src/hypothesis-artifacts/ (a git-ignored path). Card memory is not read here.
set -uo pipefail

SRC=/job/src
ART="$SRC/hypothesis-artifacts"
mkdir -p "$ART"
: >"$ART/hypothesis.log"
FAIL=0
note() { printf '[hyp] %s\n' "$*"; }
bad()  { printf '[hyp] FAIL: %s\n' "$*" | tee -a "$ART/hypothesis.log" >&2; FAIL=1; }

# --- the frozen shipping command line, PLAIN (no --spec-type) -------------------------------
MODEL=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
NGRAM=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf
MMPROJ=/cache/models/mmproj-Qwen4-35B-A3B-BF16.gguf
REFTEXT="$SRC/harness/reference-text.txt"
PORT=8093
PLAN_FLAGS=(-m "$MODEL" --mmproj "$MMPROJ" --no-mmproj-offload -ngl 42 -cmoe -c 131072 --parallel 1 --ple "$NGRAM" -lv 4 --image-min-tokens 1024)

# --- phase 0: closure and Vulkan runtime (idempotent, same as the speed baseline) -----------
note "phase 0: startup"
CLOSURE=$(cat /cache/vulkan-store/path.txt 2>/dev/null || true)
if [ -z "$CLOSURE" ]; then
  bad "closure not provisioned: /cache/vulkan-store/path.txt is missing (run the build first)"; exit 1
fi
if [ ! -x "$CLOSURE/bin/llama-server" ]; then
  note "extracting closure $CLOSURE from /cache/vulkan-store"
  nix copy --extra-experimental-features "nix-command flakes" --from file:///cache/vulkan-store "$CLOSURE" \
    || { bad "closure extract failed from /cache/vulkan-store"; exit 1; }
fi
BIN="$CLOSURE/bin"
[ -x "$BIN/llama-server" ] || { bad "llama-server not in the closure $BIN"; exit 1; }
note "closure: $CLOSURE"

NIX="nix --extra-experimental-features nix-command --extra-experimental-features flakes"
GLVND_LIB=$($NIX build --no-link --print-out-paths nixpkgs#libglvnd.out 2>/dev/null)/lib
X11_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libX11.out 2>/dev/null)/lib
XEXT_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libXext.out 2>/dev/null)/lib
if [ ! -f "$GLVND_LIB/libEGL.so.1" ]; then
  bad "libglvnd build failed: libEGL.so.1 not found"; exit 1
fi
export LD_LIBRARY_PATH="/usr/lib:$X11_LIB:$XEXT_LIB:$GLVND_LIB"
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json
note "Vulkan libs on LD_LIBRARY_PATH"

for f in "$MODEL" "$NGRAM" "$MMPROJ"; do
  [ -f "$f" ] || { bad "model file missing: $f (run fetch-model.sh first)"; exit 1; }
done
note "model files present"

if [ ! -x /cache/jqprofile/bin/jq ]; then
  note "installing jq into /cache/jqprofile"
  nix profile install --profile /cache/jqprofile --extra-experimental-features "nix-command flakes" nixpkgs#jq \
    || { bad "jq install failed"; exit 1; }
fi
JQ=/cache/jqprofile/bin/jq

# cgroup memory cap, recorded (a Medion run without the cap recorded must not happen)
CG=/sys/fs/cgroup
{
  echo "memory.max=$(cat "$CG/memory.max" 2>/dev/null)"
  echo "memory.current.at.start=$(cat "$CG/memory.current" 2>/dev/null)"
} >"$ART/cgroup-cap.log"
note "cgroup cap: $(cat "$ART/cgroup-cap.log")"

# --- server lifecycle (same as the speed baseline) ------------------------------------------
SERVER_PID=""
start_server() { # $1 = log file, rest = llama-server args
  local log="$1"; shift
  "$BIN/llama-server" --port "$PORT" --host 127.0.0.1 "$@" >"$log" 2>&1 &
  SERVER_PID=$!
  local i
  for i in $(seq 1 900); do
    kill -0 "$SERVER_PID" 2>/dev/null || return 2
    curl -sf "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}
stop_server() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  wait "$SERVER_PID" 2>/dev/null
  SERVER_PID=""
}

# --- the speed prompt: a ~4096-token slice of the frozen reference text ----------------------
PROMPT_BYTES=20000
head -c "$PROMPT_BYTES" "$REFTEXT" >"$ART/hyp-prompt.txt"
PROMPT="$(cat "$ART/hyp-prompt.txt")"
GEN_TOKENS=128

# --- measure one configuration: env vars already exported by the caller ---------------------
measure_run() { # $1 = label
  local label="$1"
  local log="$ART/server-$label.log"
  note "run: server $label"
  start_server "$log" "${PLAN_FLAGS[@]}" || {
    bad "server $label did not become ready (rc=$?, see $log)"; return 1; }
  note "server $label ready"
  local body
  body=$("$JQ" -n --arg p "$PROMPT" --argjson m "$GEN_TOKENS" \
    '{messages:[{role:"user",content:$p}],temperature:0,seed:1234,max_tokens:$m}')
  if ! curl -sf "http://127.0.0.1:$PORT/v1/chat/completions" -H "Content-Type: application/json" -d "$body" \
       >"$ART/response-$label.json" 2>"$ART/curl-$label.err"; then
    bad "request $label failed (see $ART/curl-$label.err)"; stop_server; return 1
  fi
  stop_server
  local prompt_ms prompt_n prompt_tps eval_ms eval_n eval_tps
  prompt_ms=$(grep -E 'prompt eval time' "$log" | tail -1 | grep -oE 'time = *[0-9.]+ ms' | grep -oE '[0-9.]+')
  prompt_n=$(grep -E 'prompt eval time' "$log" | tail -1 | grep -oE 'ms / *[0-9]+' | grep -oE '[0-9]+$')
  prompt_tps=$(grep -E 'prompt eval time' "$log" | tail -1 | grep -oE '[0-9.]+ tokens per second' | grep -oE '^[0-9.]+')
  eval_ms=$(grep -E 'eval time' "$log" | grep -v 'prompt eval' | tail -1 | grep -oE 'time = *[0-9.]+ ms' | grep -oE '[0-9.]+')
  eval_n=$(grep -E 'eval time' "$log" | grep -v 'prompt eval' | tail -1 | grep -oE 'ms / *[0-9]+' | grep -oE '[0-9]+$')
  eval_tps=$(grep -E 'eval time' "$log" | grep -v 'prompt eval' | tail -1 | grep -oE '[0-9.]+ tokens per second' | grep -oE '^[0-9.]+')
  {
    echo "label=$label"
    echo "prompt_ms=$prompt_ms"
    echo "prompt_tokens=$prompt_n"
    echo "prompt_tokens_per_second=$prompt_tps"
    echo "eval_ms=$eval_ms"
    echo "eval_runs=$eval_n"
    echo "eval_tokens_per_second=$eval_tps"
  } >"$ART/timing-$label.log"
  note "run $label: prompt $prompt_tps tok/s ($prompt_n tokens), generation $eval_tps tok/s ($eval_n tokens)"
}

# --- the hypotheses: baseline then one env var each -----------------------------------------
note "run: baseline (plain, no env vars)"
measure_run baseline || true

note "run: GGML_VK_DISABLE_MMVQ"
export GGML_VK_DISABLE_MMVQ=1
measure_run disable-mmvq || true
unset GGML_VK_DISABLE_MMVQ

note "run: GGML_VK_FORCE_MMVQ"
export GGML_VK_FORCE_MMVQ=1
measure_run force-mmvq || true
unset GGML_VK_FORCE_MMVQ

note "run: GGML_VK_DISABLE_FUSION"
export GGML_VK_DISABLE_FUSION=1
measure_run disable-fusion || true
unset GGML_VK_DISABLE_FUSION

# --- summary -------------------------------------------------------------------------------
{
  echo "hypothesis runs (Medion RTX 2080, PLAIN configuration, these are Medion numbers)"
  echo "prompt bytes=$PROMPT_BYTES generation tokens=$GEN_TOKENS temperature=0 seed=1234"
  echo ""
  printf '%-16s %14s %14s\n' "config" "prompt tok/s" "generation tok/s"
  for label in baseline disable-mmvq force-mmvq disable-fusion; do
    if [ -f "$ART/timing-$label.log" ]; then
      pt=$(grep 'prompt_tokens_per_second' "$ART/timing-$label.log" | cut -d= -f2)
      et=$(grep 'eval_tokens_per_second' "$ART/timing-$label.log" | cut -d= -f2)
      printf '%-16s %14s %14s\n' "$label" "${pt:-n/a}" "${et:-n/a}"
    fi
  done
} >"$ART/hypothesis-summary.txt"

note "summary written to $ART/hypothesis-summary.txt"
cat "$ART/hypothesis-summary.txt"
if [ "$FAIL" -ne 0 ]; then
  note "FAILURES recorded in $ART/hypothesis.log"
  exit 1
fi
note "hypothesis runs complete"
exit 0