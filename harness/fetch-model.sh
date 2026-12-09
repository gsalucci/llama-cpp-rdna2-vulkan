#!/usr/bin/env bash
# harness/fetch-model.sh — runs IN the Medion box. Downloads the IQ3_XXS build, its n-gram
# table (Q8_0, named as the build's file 2 of 2) and the vision projector into /cache/models,
# then verifies SHA-256 against the values below (HF API metadata, 2026-12-09).
set -euo pipefail
DEST=/cache/models
mkdir -p "$DEST"
BASE="https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/main"

# file-on-HF  local-name  expected-sha256  expected-size
fetch() {
  local hf="$1" name="$2" sha="$3" size="$4"
  local out="$DEST/$name"
  if [ -f "$out" ]; then
    local got; got=$(sha256sum "$out" | cut -d' ' -f1)
    if [ "$got" = "$sha" ]; then echo "OK (cached): $name"; return 0; fi
    echo "STALE (sha mismatch, redownloading): $name"; rm -f "$out"
  fi
  echo "downloading $hf -> $name"
  curl -L --fail -C - -o "$out" "$BASE/$hf"
  local got; got=$(sha256sum "$out" | cut -d' ' -f1)
  local gsize; gsize=$(stat -c %s "$out")
  if [ "$got" != "$sha" ] || [ "$gsize" != "$size" ]; then
    echo "VERIFY FAILED: $name got=$got want=$sha size=$gsize want=$size" >&2
    exit 1
  fi
  echo "VERIFIED: $name sha256=$got size=$gsize"
}

fetch "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf" \
      "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf" \
      "6c9edd5ee7913f23bb57160408b0f9c7acf9d92354b84dcaba7bdbc0a0e5b033" 15537914144

fetch "ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf" \
      "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf" \
      "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e" 21760487616

fetch "mmproj-Qwen4-35B-A3B-BF16.gguf" \
      "mmproj-Qwen4-35B-A3B-BF16.gguf" \
      "93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a" 902822048

echo "ALL FILES VERIFIED"