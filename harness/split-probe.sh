#!/usr/bin/env bash
# Focused derivation probe for the rehearsal gate's split allowlist (milestone 4, check 7).
# Runs ONLY the shipping MTP-on configuration with GGML_SCHED_DEBUG=2 and -lv 5 over one text-only
# prompt, so the processor-side node names can be read and frozen into harness/allowed-cpu-ops.txt
# before the gate run. Not a gate; a derivation tool. Writes m4-artifacts/split-probe.log.
set -uo pipefail
SRC=/job/src
ART="$SRC/m4-artifacts"
mkdir -p "$ART"
note() { printf '[probe] %s\n' "$*"; }
bad()  { printf '[probe] FAIL: %s\n' "$*"; exit 1; }

CLOSURE=$(cat /cache/vulkan-store/path.txt 2>/dev/null || true)
[ -n "$CLOSURE" ] || bad "closure not provisioned (/cache/vulkan-store/path.txt missing)"
if [ ! -x "$CLOSURE/bin/llama-server" ]; then
  note "extracting closure $CLOSURE"
  nix copy --extra-experimental-features "nix-command flakes" --from file:///cache/vulkan-store "$CLOSURE" || bad "closure extract failed"
fi
BIN="$CLOSURE/bin"
[ -x "$BIN/llama-server" ] || bad "llama-server not in the closure"

NIX="nix --extra-experimental-features nix-command --extra-experimental-features flakes"
GLVND_LIB=$($NIX build --no-link --print-out-paths nixpkgs#libglvnd.out 2>/dev/null)/lib
X11_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libX11.out 2>/dev/null)/lib
XEXT_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libXext.out 2>/dev/null)/lib
[ -f "$GLVND_LIB/libEGL.so.1" ] || bad "libglvnd build failed"
export LD_LIBRARY_PATH="/usr/lib:$X11_LIB:$XEXT_LIB:$GLVND_LIB"
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json

MODEL=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
MMPROJ=/cache/models/mmproj-Qwen4-35B-A3B-BF16.gguf
[ -f "$MODEL" ] || bad "model missing"
PORT=8089
JQ=/cache/jqprofile/bin/jq
[ -x "$JQ" ] || { nix profile install --profile /cache/jqprofile --extra-experimental-features "nix-command flakes" nixpkgs#jq >/dev/null 2>&1 || bad "jq install failed"; }

LOG="$ART/split-probe.log"
export GGML_SCHED_DEBUG=2
note "loading server (MTP-on, -lv 5, GGML_SCHED_DEBUG=2)"
"$BIN/llama-server" --port "$PORT" --host 127.0.0.1 \
  -m "$MODEL" --mmproj "$MMPROJ" --no-mmproj-offload -ngl 42 -cmoe -c 131072 --parallel 1 \
  --spec-type draft-mtp -lv 5 >"$LOG" 2>&1 &
SRV=$!
ready=0
for i in $(seq 1 900); do
  kill -0 "$SRV" 2>/dev/null || { bad "server died during load"; }
  if curl -sf "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then ready=1; break; fi
  sleep 2
done
[ "$ready" -eq 1 ] || bad "server readiness timeout"
note "server ready"

body=$("$JQ" -n --arg p "The capital of France is" --argjson m 8 '{messages:[{role:"user",content:$p}],temperature:0,seed:1234,max_tokens:$m}')
curl -sf "http://127.0.0.1:$PORT/v1/chat/completions" -H "Content-Type: application/json" -d "$body" >/dev/null 2>&1 || note "prompt request failed (log still has the load-time split)"
sleep 2
kill "$SRV" 2>/dev/null; wait "$SRV" 2>/dev/null

note "SPLIT lines: $(grep -c '## SPLIT' "$LOG")"
note "node lines: $(grep -c '^node #' "$LOG")"
note "probe done"