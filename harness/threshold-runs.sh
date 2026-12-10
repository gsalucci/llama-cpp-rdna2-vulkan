#!/usr/bin/env bash
# harness/threshold-runs.sh — runs INSIDE the Medion box (synced with the repo). Pre-gate measurement
# that freezes the divergence threshold (docs/designs/milestone-4-rehearsal-gate.md CUJ 2,
# harness/thresholds.md:13-20). Two processor-only llama-perplexity runs at identical -c 4096 over the
# frozen reference text:
#   run A  saves the reference logits to /cache/m4/ref.kld and writes the cache key
#          /cache/m4/ref.key = "<closure>|<sha256(reference-text)>|4096".
#   run B  runs against A's base (--kl-divergence); two deterministic processor runs measure exactly
#          zero self-noise, so the 99th percentile is 0 and the threshold collapses to the margin.
# Records the self-noise statistics and the vocabulary size (read from run A's log) for the evidence
# entry. Logs and the artifacts stay under /job/src/m4-artifacts (git-ignored) and /cache/m4.
set -uo pipefail

SRC=/job/src
ART="$SRC/m4-artifacts"
mkdir -p "$ART" /cache/m4
FAIL=0
note() { printf '[threshold] %s\n' "$*"; }
bad()  { printf '[threshold] FAIL: %s\n' "$*" | tee -a "$ART/threshold.log" >&2; FAIL=1; }

# closure (idempotent extract, same as the gate body)
CLOSURE=$(cat /cache/vulkan-store/path.txt 2>/dev/null || true)
if [ -z "$CLOSURE" ]; then bad "closure not provisioned (/cache/vulkan-store/path.txt missing)"; exit 1; fi
if [ ! -x "$CLOSURE/bin/llama-perplexity" ]; then
  note "extracting closure $CLOSURE from /cache/vulkan-store"
  nix copy --extra-experimental-features "nix-command flakes" --from file:///cache/vulkan-store "$CLOSURE" \
    || { bad "closure extract failed"; exit 1; }
fi
BIN="$CLOSURE/bin"
[ -x "$BIN/llama-perplexity" ] || { bad "llama-perplexity not in the closure"; exit 1; }

# model files verified (idempotent SHA-256)
bash "$SRC/harness/fetch-model.sh" >"$ART/fetch-model-threshold.log" 2>&1 \
  || { bad "model verification failed"; exit 1; }

# Vulkan runtime libs (harmless for -ngl 0, but the binary links libvulkan; set them for safety)
NIX="nix --extra-experimental-features nix-command --extra-experimental-features flakes"
GLVND_LIB=$($NIX build --no-link --print-out-paths nixpkgs#libglvnd.out 2>/dev/null)/lib
X11_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libX11.out 2>/dev/null)/lib
XEXT_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libXext.out 2>/dev/null)/lib
export LD_LIBRARY_PATH="/usr/lib:$X11_LIB:$XEXT_LIB:$GLVND_LIB"
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json

MODEL=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
REFTEXT="$SRC/harness/reference-text.txt"
[ -f "$REFTEXT" ] || { bad "reference text missing ($REFTEXT)"; exit 1; }
PPL=(-m "$MODEL" -c 4096 -f "$REFTEXT" --temp 0 -ngl 0)

# cache key: build identity + text hash + n_ctx (matches the gate body's run-C check)
TEXT_HASH=$(sha256sum "$REFTEXT" | cut -d' ' -f1)
printf '%s|%s|4096\n' "$CLOSURE" "$TEXT_HASH" > /cache/m4/ref.key
note "cache key written: $CLOSURE|$TEXT_HASH|4096"

# run A: save the reference logits
note "run A: saving reference logits to /cache/m4/ref.kld"
timeout 5400 "$BIN/llama-perplexity" "${PPL[@]}" --save-all-logits /cache/m4/ref.kld \
  >"$ART/run-a.log" 2>&1
rcA=$?
note "run A exit $rcA"
[ $rcA -eq 0 ] || bad "run A failed (exit $rcA, see m4-artifacts/run-a.log)"
[ -s /cache/m4/ref.kld ] || bad "run A produced no logits file (/cache/m4/ref.kld empty)"
# vocabulary size (Question 5), read from run A's log
grep -iE "vocab|n_vocab" "$ART/run-a.log" | head -3 >"$ART/run-a-vocab.log" 2>/dev/null || true

# run B: self-noise against A's base
note "run B: self-noise against the cached base"
timeout 5400 "$BIN/llama-perplexity" "${PPL[@]}" --kl-divergence --kl-divergence-base /cache/m4/ref.kld \
  >"$ART/run-b.log" 2>&1
rcB=$?
note "run B exit $rcB"
[ $rcB -eq 0 ] || bad "run B failed (exit $rcB, see m4-artifacts/run-b.log)"
if grep -q "KL divergence statistics" "$ART/run-b.log"; then
  note "run B: KL statistics block present"
  grep -E "KL divergence|p99|99.0%|median|mean|samples" "$ART/run-b.log" | head -20 >"$ART/run-b-selfnoise.txt"
else
  bad "run B: KL statistics block absent (threshold cannot be derived)"
fi

note "threshold runs done, FAIL=$FAIL"
exit $FAIL