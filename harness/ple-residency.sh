#!/usr/bin/env bash
# harness/ple-residency.sh — runs INSIDE the Medion box (synced with the repo).
# Milestone 5 item: measure the real resident pages of the n-gram (PLE) table, replacing the
# memory plan's 272 MiB upper-bound estimate (rdna2/memplan.md:85). The table is mmap'd and
# lazy-read, so only touched rows are resident; this measures how many pages the kernel actually
# holds after a representative prompt.
#
# Method: start the server with the shipping flags, send one chat completion (the PLE table is
# consulted during generation, so resident pages reflect real use), then read the server's
# smaps_rollup and the per-mapping smaps for the n-gram file. smaps_rollup gives Rss/Pss for the
# whole process; the per-mapping lines for the n-gram file give its own resident share. The box
# image has no awk, so parsing is grep + shell arithmetic only.
set -uo pipefail

SRC=/job/src
ART="$SRC/ple-artifacts"
mkdir -p "$ART"
: >"$ART/ple.log"
FAIL=0
note() { printf '[ple] %s\n' "$*"; }
bad()  { printf '[ple] FAIL: %s\n' "$*" | tee -a "$ART/ple.log" >&2; FAIL=1; }

# --- the frozen shipping command line (same as rehearsal-body.sh / speed-baseline.sh) --------
MODEL=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
NGRAM=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf
MMPROJ=/cache/models/mmproj-Qwen4-35B-A3B-BF16.gguf
REFTEXT="$SRC/harness/reference-text.txt"
PORT=8091
PLAN_FLAGS=(-m "$MODEL" --mmproj "$MMPROJ" --no-mmproj-offload -ngl 42 -cmoe -c 131072 --parallel 1 --ple "$NGRAM" -lv 4 --image-min-tokens 1024)
SHIP_FLAGS=("${PLAN_FLAGS[@]}" --spec-type draft-mtp)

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

# --- server lifecycle -----------------------------------------------------------------------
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

# --- one representative prompt: the PLE table is consulted during generation ----------------
PROMPT_BYTES=20000
head -c "$PROMPT_BYTES" "$REFTEXT" >"$ART/ple-prompt.txt"
PROMPT="$(cat "$ART/ple-prompt.txt")"
GEN_TOKENS=128

note "phase 1: server up, one prompt, then read the n-gram table's resident pages"
log="$ART/server-ple.log"
start_server "$log" "${SHIP_FLAGS[@]}" || { bad "server did not become ready (rc=$?, see $log)"; exit 1; }
note "server ready"

body=$("$JQ" -n --arg p "$PROMPT" --argjson m "$GEN_TOKENS" \
  '{messages:[{role:"user",content:$p}],temperature:0,seed:1234,max_tokens:$m}')
if ! curl -sf "http://127.0.0.1:$PORT/v1/chat/completions" -H "Content-Type: application/json" -d "$body" \
     >"$ART/response-ple.json" 2>"$ART/curl-ple.err"; then
  bad "prompt request failed (see $ART/curl-ple.err)"; stop_server; exit 1
fi
note "prompt done; reading resident pages of pid $SERVER_PID"

# smaps_rollup: whole-process Rss/Pss (the n-gram pages are file-backed, in Rss, not anon)
if [ -r "/proc/$SERVER_PID/smaps_rollup" ]; then
  cp "/proc/$SERVER_PID/smaps_rollup" "$ART/smaps-rollup.log"
else
  bad "cannot read /proc/$SERVER_PID/smaps_rollup"
fi

# Per-mapping: find the n-gram file's mapping and sum its Rss. The box has no awk, so the
# mapping header is located with grep and the Rss line that follows is read with grep + cut.
# smaps layout: a header line (address perms offset dev inode pathname), then Rss: <kB> kB.
NGRAM_BASE=$(basename "$NGRAM")
note "looking for mappings of $NGRAM_BASE"
: >"$ART/ngram-mappings.log"
# The n-gram file may be mapped as one region or several; capture every mapping whose pathname
# ends with the n-gram file name, then sum the Rss of each. grep -A prints the Rss line after
# each header; the value is the first number on the Rss line.
total_rss_kb=0
mapping_count=0
while IFS= read -r header; do
  # header looks like: 7f....  r--p 00000000 08:01  12345  /cache/models/...00002.gguf
  # The Rss line is "   Rss:   <kB> kB" with leading spaces; the first number on the line is the
  # value. grep -oE takes it directly (a ${var%% *} strip breaks on the leading spaces -> empty).
  rss_line=$(grep -A 20 -F "$header" "/proc/$SERVER_PID/smaps" 2>/dev/null | grep -m 1 'Rss:' || true)
  rss_kb=$(printf '%s' "$rss_line" | grep -oE '[0-9]+' | head -n1)
  case "$rss_kb" in ''|*[!0-9]*) rss_kb=0 ;; esac
  total_rss_kb=$((total_rss_kb + rss_kb))
  mapping_count=$((mapping_count + 1))
  printf '%s\n  %s\n' "$header" "$rss_line" >>"$ART/ngram-mappings.log"
done < <(grep -F "$NGRAM_BASE" "/proc/$SERVER_PID/smaps" 2>/dev/null || true)

if [ "$mapping_count" -eq 0 ]; then
  bad "no mapping found for the n-gram file $NGRAM_BASE in smaps (is --ple loaded?)"
else
  note "n-gram mappings: $mapping_count, total Rss $total_rss_kb kB"
fi

stop_server

# --- summary -------------------------------------------------------------------------------
{
  echo "PLE (n-gram) table residency (Medion, shipping configuration)"
  echo "prompt bytes=$PROMPT_BYTES generation tokens=$GEN_TOKENS temperature=0 seed=1234"
  echo "ngram file: $NGRAM"
  echo "ngram mappings: $mapping_count"
  echo "ngram resident Rss: $total_rss_kb kB ($((total_rss_kb / 1024)) MiB)"
  if [ -f "$ART/smaps-rollup.log" ]; then
    echo "--- smaps_rollup (whole process) ---"
    cat "$ART/smaps-rollup.log"
  fi
} >"$ART/ple-summary.txt"

note "summary written to $ART/ple-summary.txt"
if [ "$FAIL" -ne 0 ]; then
  note "FAILURES recorded in $ART/ple.log"
  exit 1
fi
note "PLE residency measurement complete"
exit 0