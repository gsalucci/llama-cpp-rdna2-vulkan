#!/usr/bin/env bash
# harness/speed-baseline.sh — runs INSIDE the Medion box (synced with the repo, like rehearsal-body.sh).
# Milestone 5 baseline: measure the shipping configuration's prompt-processing and generation speed on
# Medion (RTX 2080), at a ~4096-token prompt. These are Medion numbers, NOT RX 6600 numbers; every RX 6600
# figure is a projection (milestone 6, harness/project.ts). The shipping configuration is the plan's flags
# with multi-token prediction on (--spec-type draft-mtp), the configuration that ships.
#
# Reuses the rehearsal body's proven setup (closure extraction, Vulkan runtime libraries, server
# lifecycle) but measures one controlled prompt instead of the known-answer set. Writes per-phase logs
# and the timing summary under /job/src/speed-artifacts/ (a git-ignored path). Card memory is NOT read
# here (nvidia-smi is not executable in this image); this script measures speed only.
set -uo pipefail

SRC=/job/src
ART="$SRC/speed-artifacts"
mkdir -p "$ART"
: >"$ART/speed.log"   # fresh fail log each run
FAIL=0
note() { printf '[speed] %s\n' "$*"; }
bad()  { printf '[speed] FAIL: %s\n' "$*" | tee -a "$ART/speed.log" >&2; FAIL=1; }

# --- the frozen shipping command line (same as rehearsal-body.sh PLAN_FLAGS + MTP) ----------
MODEL=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
NGRAM=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf
MMPROJ=/cache/models/mmproj-Qwen4-35B-A3B-BF16.gguf
REFTEXT="$SRC/harness/reference-text.txt"
PORT=8090
# -lv 4: the "lazy read enabled" line is a GGML INFO message mapped to LOG_LEVEL_TRACE (log-only).
PLAN_FLAGS=(-m "$MODEL" --mmproj "$MMPROJ" --no-mmproj-offload -ngl 42 -cmoe -c 131072 --parallel 1 --ple "$NGRAM" -lv 4 --image-min-tokens 1024)
# the shipping configuration adds the model's own MTP head for speculative decoding
SHIP_FLAGS=("${PLAN_FLAGS[@]}" --spec-type draft-mtp)

# --- phase 0: closure and Vulkan runtime (idempotent, same as the rehearsal body) -----------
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

# Vulkan runtime libraries the NVIDIA driver needs but the Container Device Interface does not mount
# (E23): libEGL.so.1 from libglvnd, plus libX11 and libXext. Built idempotently; the .out output is
# required (plain xorg.libX11 prints the -man output first, which has no lib/).
NIX="nix --extra-experimental-features nix-command --extra-experimental-features flakes"
GLVND_LIB=$($NIX build --no-link --print-out-paths nixpkgs#libglvnd.out 2>/dev/null)/lib
X11_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libX11.out 2>/dev/null)/lib
XEXT_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libXext.out 2>/dev/null)/lib
if [ ! -f "$GLVND_LIB/libEGL.so.1" ]; then
  bad "libglvnd build failed: libEGL.so.1 not found (Vulkan cannot load the NVIDIA driver)"; exit 1
fi
export LD_LIBRARY_PATH="/usr/lib:$X11_LIB:$XEXT_LIB:$GLVND_LIB"
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json
note "Vulkan libs on LD_LIBRARY_PATH"

# model files present (fetch-model.sh verified them in earlier runs; this script does not re-download)
for f in "$MODEL" "$NGRAM" "$MMPROJ"; do
  [ -f "$f" ] || { bad "model file missing: $f (run fetch-model.sh first)"; exit 1; }
done
note "model files present"

# jq: the box image has none; install into a profile under /cache so it survives recreation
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

# --- server lifecycle (same as the rehearsal body) ------------------------------------------
SERVER_PID=""
start_server() { # $1 = log file, rest = llama-server args
  local log="$1"; shift
  "$BIN/llama-server" --port "$PORT" --host 127.0.0.1 "$@" >"$log" 2>&1 &
  SERVER_PID=$!
  local i
  for i in $(seq 1 900); do
    kill -0 "$SERVER_PID" 2>/dev/null || return 2   # server died during load
    curl -sf "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1                                           # readiness timeout
}
stop_server() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  wait "$SERVER_PID" 2>/dev/null
  SERVER_PID=""
}

# --- the speed prompt: a ~4096-token slice of the frozen reference text ----------------------
# The projection length is 4096 tokens (MISSION.md:10). The reference text tokenizes at ~4.9 bytes per
# token, so 20000 bytes lands near 4096; the server reports the exact token count, so the summary
# records the measured N, not the target. The content is irrelevant to speed; this is the same frozen
# reference text the divergence measurement uses, so the baseline and the KL run share a source.
PROMPT_BYTES=20000
head -c "$PROMPT_BYTES" "$REFTEXT" >"$ART/speed-prompt.txt"
PROMPT="$(cat "$ART/speed-prompt.txt")"
GEN_TOKENS=128

# --- measure one phase: start the server, send the prompt, read the timing lines -------------
measure_phase() { # $1 = label, rest = extra llama-server args
  local label="$1"; shift
  local log="$ART/server-$label.log"
  note "phase: server $label"
  start_server "$log" "${SHIP_FLAGS[@]}" "$@" || {
    bad "server $label did not become ready (rc=$?, see $log)"; return 1; }
  note "server $label ready"
  # one chat completion: the ~4096-token prompt is processed, then GEN_TOKENS are generated
  local body resp
  body=$("$JQ" -n --arg p "$PROMPT" --argjson m "$GEN_TOKENS" \
    '{messages:[{role:"user",content:$p}],temperature:0,seed:1234,max_tokens:$m}')
  if ! curl -sf "http://127.0.0.1:$PORT/v1/chat/completions" -H "Content-Type: application/json" -d "$body" \
       >"$ART/response-$label.json" 2>"$ART/curl-$label.err"; then
    bad "speed request $label failed (see $ART/curl-$label.err)"; stop_server; return 1
  fi
  stop_server
  # the timing lines the server prints per request (slot print_timing). The token count is the number
  # after "ms /" (both lines read "/ N tokens"; "ms per token" does not match "ms /").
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
  note "speed $label: prompt $prompt_tps tok/s ($prompt_n tokens in $prompt_ms ms), generation $eval_tps tok/s ($eval_n tokens in $eval_ms ms)"
}

# the shipping configuration is measured; the plain configuration's prompt-processing is identical
# (MTP affects generation only), so one shipping run records both numbers for the baseline.
measure_phase ship || true

# --- summary -------------------------------------------------------------------------------
{
  echo "speed baseline (Medion RTX 2080, shipping configuration, these are Medion numbers)"
  echo "prompt bytes=$PROMPT_BYTES generation tokens=$GEN_TOKENS temperature=0 seed=1234"
  if [ -f "$ART/timing-ship.log" ]; then
    cat "$ART/timing-ship.log"
  fi
} >"$ART/speed-summary.txt"

note "summary written to $ART/speed-summary.txt"
if [ "$FAIL" -ne 0 ]; then
  note "FAILURES recorded in $ART/speed.log"
  exit 1
fi
note "speed baseline complete"
exit 0