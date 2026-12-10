#!/usr/bin/env bash
# harness/dispatch-count.sh — runs INSIDE the Medion box (synced with the repo).
# Milestone 6, the main speed lever (MISSION.md:246-252): count the graphics-card dispatches the
# graph submits per generated token. The count does not depend on the card, so this Medion number
# feeds the RX 6600 projection (harness/project.ts) directly.
#
# STATUS (2026-12-10): BLOCKED by a latent upstream bug, recorded in rdna2/EVIDENCE.md E31. The
# perf logger asserts the compute context is expired at the start of each graph compute
# (ggml-vulkan.cpp:16547), but load-time buffer preallocation (:14342) leaves it held, so the first
# compute aborts (GGML_ASSERT failure, exit 1). --no-warmup only moves the crash to the image warmup.
# Until that is fixed, harness/project.ts uses a labeled dispatch estimate instead of a measurement,
# and the mission's "never lower than the cost you measure on Medion" floor is unmet. This script is
# kept as the documented method for when the bug is fixed; it is not a working measurement today.
#
# Method: run the PLAIN configuration (no --spec-type; the base model forward pass, which the
# projection's base term uses before the MTP speedup multiplier) with GGML_VK_PERF_LOGGER=1 and
# GGML_VK_PERF_LOGGER_FREQUENCY=1, so every graph compute prints a "Vulkan Timings:" block with one
# line per dispatch (fusion group). A short prompt processes in one ubatch; a fixed generation of
# GEN_TOKENS tokens produces GEN_TOKENS generation blocks. Dispatches per token = the dispatch
# lines of the generation blocks divided by GEN_TOKENS. The perf logger runs synchronously (it
# waits on each dispatch), which inflates per-dispatch TIME but not the COUNT — the count is the
# lever, the time is only a conservative upper bound for the dispatch cost.
set -uo pipefail

SRC=/job/src
ART="$SRC/dispatch-artifacts"
mkdir -p "$ART"
: >"$ART/dispatch.log"
FAIL=0
note() { printf '[dispatch] %s\n' "$*"; }
bad()  { printf '[dispatch] FAIL: %s\n' "$*" | tee -a "$ART/dispatch.log" >&2; FAIL=1; }

# --- the shipping command line, PLAIN (no --spec-type) --------------------------------------
MODEL=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
NGRAM=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf
MMPROJ=/cache/models/mmproj-Qwen4-35B-A3B-BF16.gguf
PORT=8092
PLAN_FLAGS=(-m "$MODEL" --mmproj "$MMPROJ" --no-mmproj-offload -ngl 42 -cmoe -c 131072 --parallel 1 --ple "$NGRAM" -lv 4 --image-min-tokens 1024)

# --- phase 0: closure and Vulkan runtime (idempotent) ---------------------------------------
note "phase 0: startup"
CLOSURE=$(cat /cache/vulkan-store/path.txt 2>/dev/null || true)
if [ -z "$CLOSURE" ]; then
  bad "closure not provisioned: /cache/vulkan-store/path.txt is missing"; exit 1
fi
if [ ! -x "$CLOSURE/bin/llama-server" ]; then
  note "extracting closure $CLOSURE from /cache/vulkan-store"
  nix copy --extra-experimental-features "nix-command flakes" --from file:///cache/vulkan-store "$CLOSURE" \
    || { bad "closure extract failed"; exit 1; }
fi
BIN="$CLOSURE/bin"
[ -x "$BIN/llama-server" ] || { bad "llama-server not in the closure $BIN"; exit 1; }
note "closure: $CLOSURE"

NIX="nix --extra-experimental-features nix-command --extra-experimental-features flakes"
GLVND_LIB=$($NIX build --no-link --print-out-paths nixpkgs#libglvnd.out 2>/dev/null)/lib
X11_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libX11.out 2>/dev/null)/lib
XEXT_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libXext.out 2>/dev/null)/lib
if [ ! -f "$GLVND_LIB/libEGL.so.1" ]; then
  bad "libglvnd build failed"; exit 1
fi
export LD_LIBRARY_PATH="/usr/lib:$X11_LIB:$XEXT_LIB:$GLVND_LIB"
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json

for f in "$MODEL" "$NGRAM" "$MMPROJ"; do
  [ -f "$f" ] || { bad "model file missing: $f"; exit 1; }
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

# --- perf logger on, print every graph ------------------------------------------------------
export GGML_VK_PERF_LOGGER=1
export GGML_VK_PERF_LOGGER_FREQUENCY=1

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

# --- short prompt (one ubatch), fixed generation --------------------------------------------
PROMPT="The capital of France is"
GEN_TOKENS=32

note "phase 1: plain config, perf logger on, one short prompt + $GEN_TOKENS tokens"
log="$ART/server-dispatch.log"
# --no-warmup: the perf logger asserts compute_ctx is expired at the start of each graph compute
# (ggml-vulkan.cpp:16547), but load-time buffer preallocation (ggml-vulkan.cpp:14342) leaves it
# held, so the warmup empty run trips the assert. Skipping the warmup moves past it.
start_server "$log" "${PLAN_FLAGS[@]}" --no-warmup || { bad "server did not become ready (rc=$?, see $log)"; exit 1; }
note "server ready"

body=$("$JQ" -n --arg p "$PROMPT" --argjson m "$GEN_TOKENS" \
  '{messages:[{role:"user",content:$p}],temperature:0,seed:1234,max_tokens:$m}')
if ! curl -sf "http://127.0.0.1:$PORT/v1/chat/completions" -H "Content-Type: application/json" -d "$body" \
     >"$ART/response-dispatch.json" 2>"$ART/curl-dispatch.err"; then
  bad "request failed (see $ART/curl-dispatch.err)"; stop_server; exit 1
fi
stop_server
note "request done"

# --- count blocks and dispatch lines (no awk in the box image: grep/tail/head/cut only) -----
# Each graph compute prints "----------------" then "Vulkan Timings:" then one line per dispatch
# ("name: N x .. us = .. us"), then "Total time: .. us.". Dispatch lines contain "us = "; the
# "Total time:" line does not. The first block is prompt processing (one ubatch for the short
# prompt); the remaining blocks are generation, one per token.
blocks=$(grep -c '^Vulkan Timings:' "$log" 2>/dev/null || true)
dispatch_lines=$(grep -c 'us = ' "$log" 2>/dev/null || true)
note "Vulkan Timings blocks: $blocks"
note "dispatch lines (contain 'us = '): $dispatch_lines"

# Line numbers of the block headers, to slice blocks with tail/head (grep -n gives "line:text").
L1=$(grep -n '^Vulkan Timings:' "$log" 2>/dev/null | head -1 | cut -d: -f1)
L2=$(grep -n '^Vulkan Timings:' "$log" 2>/dev/null | head -2 | tail -1 | cut -d: -f1)
L3=$(grep -n '^Vulkan Timings:' "$log" 2>/dev/null | head -3 | tail -1 | cut -d: -f1)
[ -n "$L1" ] || { bad "no Vulkan Timings block in the log (is GGML_VK_PERF_LOGGER on?)"; stop_server; exit 1; }

# First block (prompt) dispatch lines: lines after L1 up to L2.
first_block_lines=0
if [ -n "$L2" ]; then
  first_block_lines=$(tail -n +"$((L1 + 1))" "$log" | head -n "$((L2 - L1 - 1))" | grep -c 'us = ' 2>/dev/null || true)
fi
note "first block (prompt) dispatch lines: $first_block_lines"
gen_dispatches=$((dispatch_lines - first_block_lines))
[ "$gen_dispatches" -lt 0 ] && gen_dispatches=0
per_token_num=$gen_dispatches
per_token=$((gen_dispatches / GEN_TOKENS))
note "generation dispatch lines: $gen_dispatches over $GEN_TOKENS tokens"
note "dispatches per token (approx): $per_token"

# --- summary -------------------------------------------------------------------------------
{
  echo "dispatch count (Medion, plain config, GGML_VK_PERF_LOGGER frequency 1)"
  echo "prompt: '$PROMPT' generation tokens=$GEN_TOKENS temperature=0 seed=1234"
  echo "Vulkan Timings blocks: $blocks"
  echo "total dispatch lines: $dispatch_lines"
  echo "first block (prompt) dispatch lines: $first_block_lines"
  echo "generation dispatch lines: $gen_dispatches"
  echo "dispatches per token (approx): $per_token"
  if [ -n "$L2" ] && [ -n "$L3" ]; then
    echo "--- per-op breakdown of the first generation block ---"
    tail -n +"$((L2 + 1))" "$log" | head -n "$((L3 - L2 - 1))" | grep 'us = ' 2>/dev/null | head -80
  fi
} >"$ART/dispatch-summary.txt"

note "summary written to $ART/dispatch-summary.txt"
if [ "$FAIL" -ne 0 ]; then
  note "FAILURES recorded in $ART/dispatch.log"
  exit 1
fi
note "dispatch count complete"
exit 0