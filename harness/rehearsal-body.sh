#!/usr/bin/env bash
# harness/rehearsal-body.sh — runs INSIDE the Medion box (synced with the repo, like fetch-model.sh).
# Milestone 4 rehearsal gate body (docs/designs/milestone-4-rehearsal-gate.md). Phases:
#   0 startup   — extract the Vulkan closure from /cache/vulkan-store, verify the model files,
#                 install jq, read the cgroup memory cap.
#   1 run C     — card perplexity (llama-perplexity, -ngl 42 -cmoe) against the cached processor-only
#                 reference logits, printing the KL-divergence statistics block.
#   2 server    — llama-server with the shipping flags: the plain configuration first (load, the 14
#                 known answers, the two images, the two long-context prompts), then the MTP-on
#                 configuration (--spec-type draft-mtp: load, card/system memory, known-answer and
#                 code-prompt re-run, draft acceptance rate). GGML_VK_MEMORY_LOGGER=1 on both.
#   3 split     — a text-only prompt on the shipping (MTP-on) configuration with GGML_SCHED_DEBUG=2
#                 and -lv 5, so the graph-split lines can be checked against the frozen allowlist.
# Writes per-check logs and the answer artifacts under /job/src/m4-artifacts/ (a git-ignored path).
# Card memory is NOT read here: nvidia-smi is not executable in this image, so the gate driver samples
# it host-side (ssh medion nvidia-smi) around this run. This body records llama.cpp's own memory
# logger output and the cgroup memory figures.
set -uo pipefail

SRC=/job/src
ART="$SRC/m4-artifacts"
mkdir -p "$ART"
: >"$ART/body.log"   # the path survives box recreation; every run starts a fresh fail log
FAIL=0
note() { printf '[body] %s\n' "$*"; }
bad()  { printf '[body] FAIL: %s\n' "$*" | tee -a "$ART/body.log" >&2; FAIL=1; }

# --- the frozen shipping command line, in one block sourced by every run --------------
MODEL=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
NGRAM=/cache/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf
MMPROJ=/cache/models/mmproj-Qwen4-35B-A3B-BF16.gguf
REFTEXT="$SRC/harness/reference-text.txt"
PROMPTS="$SRC/harness/known-answers/prompts.tsv"
PORT=8089
# the plan's flags (milestone 3): all 41 blocks on the card, experts on the card too, projector on CPU
# --ple adds the n-gram table as a model shard (alias for --shard)
# -lv 4: the "lazy read enabled" line is a GGML INFO message, which common/log.cpp maps to
# LOG_LEVEL_TRACE (verbosity 4); at the default -lv 3 it is never printed. Log-only, no inference effect.
# --image-min-tokens 1024: the server warns the 640x200 known-answer BMPs yield far under the 1024 image
# tokens Qwen-VL needs to ground correctly (run 4: the plain run appended "Text appears in the image."
# while the MTP run read the text exactly — unstable grounding on a near-tie). The flag is the model's own
# suggestion; it only affects image tokenization, never text prompts or the graph split. Config change,
# recorded in rdna2/EVIDENCE.md.
PLAN_FLAGS=(-m "$MODEL" --mmproj "$MMPROJ" --no-mmproj-offload -ngl 42 -cmoe -c 131072 --parallel 1 --ple "$NGRAM" -lv 4 --image-min-tokens 1024)
# perplexity runs share this block and differ only in backend and logits handling
PPL_FLAGS=(-m "$MODEL" -c 4096 -f "$REFTEXT" --temp 0 --ple "$NGRAM")

# --- phase 0: startup ----------------------------------------------------------------
note "phase 0: startup"

# closure: provisioned by the build into /cache/vulkan-store as a Nix binary cache (survives box
# recreation). Extract idempotently: if the recorded path is already in /nix/store, do nothing.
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
for tool in llama-server llama-cli llama-perplexity; do
  [ -x "$BIN/$tool" ] || { bad "$tool not in the closure $BIN"; exit 1; }
done
note "closure: $CLOSURE (llama-server, llama-cli, llama-perplexity present)"

# Vulkan runtime libraries the NVIDIA driver needs but the Container Device Interface does not mount.
# libGLX_nvidia.so.0 dlopen's the vendor-neutral libEGL.so.1 (from libglvnd) during
# vk_icdGetInstanceProcAddr; without it the driver returns no vkCreateInstance and llama.cpp falls
# back to CPU ("no usable GPU found"). libX11 and libXext are hard dependencies of libGLX_nvidia.
# Built idempotently: instant once in /nix/store, pulled from the Nix binary cache otherwise. The
# .out output is required — plain nixpkgs#xorg.libX11 prints the -man output first, which has no lib/.
NIX="nix --extra-experimental-features nix-command --extra-experimental-features flakes"
GLVND_LIB=$($NIX build --no-link --print-out-paths nixpkgs#libglvnd.out 2>/dev/null)/lib
X11_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libX11.out 2>/dev/null)/lib
XEXT_LIB=$($NIX build --no-link --print-out-paths nixpkgs#xorg.libXext.out 2>/dev/null)/lib
if [ ! -f "$GLVND_LIB/libEGL.so.1" ]; then
  bad "libglvnd build failed: libEGL.so.1 not found (Vulkan cannot load the NVIDIA driver)"; exit 1
fi
export LD_LIBRARY_PATH="/usr/lib:$X11_LIB:$XEXT_LIB:$GLVND_LIB"
# the loader must find the NVIDIA manifest; /etc/vulkan/icd.d is not on the nix loader's search path
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json
note "Vulkan libs: libglvnd=$GLVND_LIB libX11=$X11_LIB libXext=$XEXT_LIB"

# model files: fetch-model.sh verifies SHA-256 and re-downloads on mismatch (idempotent)
bash "$SRC/harness/fetch-model.sh" >"$ART/fetch-model.log" 2>&1 \
  || { bad "model verification failed (see m4-artifacts/fetch-model.log)"; exit 1; }
note "model files verified"

# jq: the box image has none; install into a profile under /cache so it survives recreation
if [ ! -x /cache/jqprofile/bin/jq ]; then
  note "installing jq into /cache/jqprofile"
  nix profile install --profile /cache/jqprofile --extra-experimental-features "nix-command flakes" nixpkgs#jq \
    >"$ART/jq-install.log" 2>&1 || { bad "jq install failed (see m4-artifacts/jq-install.log)"; exit 1; }
fi
JQ=/cache/jqprofile/bin/jq

# cgroup memory cap, recorded (a run without the cap recorded must not happen)
CG=/sys/fs/cgroup
{
  echo "memory.max=$(cat "$CG/memory.max" 2>/dev/null)"
  echo "memory.current.at.start=$(cat "$CG/memory.current" 2>/dev/null)"
} >"$ART/cgroup-cap.log"
note "cgroup cap: $(cat "$ART/cgroup-cap.log")"

# the reference-logits cache key (build identity + text hash + n_ctx + n_vocab); run C checks it
REFKEY=/cache/m4/ref.key
if [ ! -f "$REFKEY" ]; then
  bad "reference-logits cache key missing (/cache/m4/ref.key); run A must run first"
fi

# --- helpers: server lifecycle and prompt asking --------------------------------------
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
# ask one text prompt at temperature 0, fixed seed; prints the answer on stdout
# 512 tokens, not 64: the chat template preserves reasoning by default, and the model thinks on
# arithmetic prompts; at 64 the think block eats the whole budget and content comes back empty
# (finish_reason=length). A higher cap only lets the answer finish; it changes no answer.
ask_text() {
  local prompt="$1" maxtok="${2:-512}"
  local body resp
  body=$("$JQ" -n --arg p "$prompt" --argjson m "$maxtok" \
    '{messages:[{role:"user",content:$p}],temperature:0,seed:1234,max_tokens:$m}')
  resp=$(curl -sf "http://127.0.0.1:$PORT/v1/chat/completions" -H "Content-Type: application/json" -d "$body") \
    || { printf '[ask_text] request failed\n' >&2; return 1; }
  printf '%s' "$resp" | "$JQ" -r '.choices[0].message.content'
}
# ask one image prompt (BMP data-URI) at temperature 0; prints the answer on stdout
ask_image() { # $1 = bmp path, $2 = question
  local bmp="$1" q="$2" b64 body resp
  b64=$(base64 -w0 "$bmp") || { printf '[ask_image] base64 failed\n' >&2; return 1; }
  # Build the JSON body with the base64 data; write it to a temp file to avoid argument length limits
  local json_file="/tmp/image-request-$$.json"
  printf '{"messages":[{"role":"user","content":[{"type":"text","text":"%s"},{"type":"image_url","image_url":{"url":"data:image/bmp;base64,%s"}}]}],"temperature":0,"seed":1234,"max_tokens":512}' \
    "$q" "$b64" > "$json_file"
  resp=$(curl -sf "http://127.0.0.1:$PORT/v1/chat/completions" -H "Content-Type: application/json" -d @"$json_file") \
    || { printf '[ask_image] request failed\n' >&2; rm -f "$json_file"; return 1; }
  rm -f "$json_file"
  printf '%s' "$resp" | "$JQ" -r '.choices[0].message.content'
}

# --- phase 1: run C, the card perplexity run against the cached reference -------------
note "phase 1: run C (card perplexity, KL divergence)"
# the cache key must match the current build identity and reference text, or the base is stale
BUILD_ID="$CLOSURE"
TEXT_HASH=$(sha256sum "$REFTEXT" | cut -d' ' -f1)
EXPECTED_KEY="$BUILD_ID|$TEXT_HASH|4096"
GOT_KEY=$(cat "$REFKEY" 2>/dev/null || true)
if [ "$GOT_KEY" != "$EXPECTED_KEY" ]; then
  bad "reference-logits cache key stale: have [$GOT_KEY], want [$EXPECTED_KEY]; re-run A"
else
  # -lv 4: the "using device Vulkan0" line is a GGML INFO message (src/llama.cpp:306), which
  # common/log.cpp maps to verbosity 4; at the default -lv 3 it is never printed, so a silent
  # CPU fallback would be indistinguishable from a card run. Log-only, no computation effect.
  "$BIN/llama-perplexity" "${PPL_FLAGS[@]}" -ngl 42 -cmoe -lv 4 \
    --kl-divergence --kl-divergence-base /cache/m4/ref.kld >"$ART/run-c-kld.log" 2>&1
  rc=$?
  note "run C exit $rc"
  # the card run must have selected the card: without this line the run may have silently fallen
  # back to the processor, and check 4 would then compare processor logits against the reference
  if grep -q "using device Vulkan0" "$ART/run-c-kld.log"; then
    note "run C: card used (Vulkan0 device selected)"
  else
    bad "run C: no 'using device Vulkan0' line — the card run did not use the card (check 4 invalid)"
  fi
  # the tool exits 0 even on failure; the gate parses the statistics block, so require it here
  if grep -q "KL divergence statistics" "$ART/run-c-kld.log"; then
    note "run C: KL statistics block present"
    grep -E "KL divergence|p99|99.0%|median|mean" "$ART/run-c-kld.log" | head -20 >"$ART/run-c-kld-summary.txt"
  else
    bad "run C: KL statistics block absent (check 4 cannot pass)"
  fi
  # the identical -c mismatch error must not appear
  if grep -q "context size" "$ART/run-c-kld.log" && grep -qi "mismatch\|does not match" "$ART/run-c-kld.log"; then
    bad "run C: n_ctx mismatch error present"
  fi
fi

# --- phase 2: the server runs (plain, then MTP-on) ------------------------------------
run_server_phase() { # $1 = label, $2.. = extra llama-server args (e.g. --spec-type draft-mtp)
  local label="$1"; shift
  local log="$ART/server-$label.log"
  note "phase 2: server $label"
  # export, not a call-prefix assignment: a prefix on a function call is not exported to the
  # server child process, so the memory logger would never turn on
  export GGML_VK_MEMORY_LOGGER=1
  # Anonymous-memory sampler. memory.peak counts reclaimable page cache, and the 37 GB mmap'd model
  # fills the cgroup to the cap on every run, so it cannot measure the system budget. The budget
  # number is the highest `anon` (memory the kernel cannot take back) in memory.stat, sampled each
  # second while the server lives.
  local anonpeak="$ART/anon-peak-$label.log"
  # grep + parameter expansion, not awk: the box image has no awk (harness/gates/correctness.sh
  # convention: pure bash + grep inside boxes). The 2>/dev/null once hid the missing tool.
  # Every sample is recorded (count, grep exit code, raw line, peak) and the cgroup log below reads
  # the peak from this file's last line: run 5's plain phase recorded anon.peak=0 although the sampler
  # read a real 3.67 GiB peak, and the file-by-file rewrite (one atomic line per sample) is the
  # authoritative record the cgroup log trusts over the anon-peak file alone.
  ( peak=0; n=0
    while :; do
      raw=$(grep '^anon ' "$CG/memory.stat" 2>/dev/null); grc=$?
      a=${raw##* }   # the value after the last space; empty when the line is absent
      if [ -n "$a" ] && [ "$a" -gt "$peak" ] 2>/dev/null; then peak=$a; fi
      n=$((n+1))
      printf '%s\n' "$peak" >"$anonpeak"
      printf 'samples=%d grep_rc=%d raw=[%s] peak=%s\n' "$n" "$grc" "$raw" "$peak" >"$ART/anon-debug-$label.log"
      sleep 1
    done ) &
  local sampler=$!
  # oom_kill never resets while the box lives (an earlier probe's kill is still counted), so the
  # signal is whether it goes UP during this run, not whether it is nonzero. Read it before.
  local oomk_before
  oomk_before=$(grep '^oom_kill ' "$CG/memory.events" 2>/dev/null)
  oomk_before=${oomk_before##* }   # empty when the line is absent (no awk in the box image)
  start_server "$log" "${PLAN_FLAGS[@]}" "$@"
  local rc=$?
  unset GGML_VK_MEMORY_LOGGER
  if [ $rc -ne 0 ]; then
    bad "server $label did not become ready (rc=$rc, see m4-artifacts/server-$label.log)"; return 1
  fi
  note "server $label ready"

  # lazy-read and mmap-warning checks on the load log
  if grep -q "lazy read enabled" "$log"; then
    note "server $label: lazy read enabled (n-gram table streams from SSD)"
  else
    bad "server $label: 'lazy read enabled' line absent (n-gram table not streaming)"
  fi
  if grep -qi "mmap is not available" "$log"; then
    bad "server $label: mmap unavailable warning present (n-gram table loaded into RAM)"
  fi

  # memory logger device totals (the logger has no peak field; the driver derives the peak)
  grep -E "Total device|device buffer|compute buffer" "$log" >"$ART/memory-$label.log" 2>/dev/null || true

  # the 14 known answers (text, longtext, image), recorded for the matcher and the MTP comparison
  local answers
  if [ "$label" = mtp ]; then answers="$ART/m4-answers-mtp.jsonl"; else answers="$ART/m4-answers.jsonl"; fi
  : >"$answers"
  local id category kind input expected path ans
  while IFS=$'\t' read -r id category kind input expected; do
    case "$id" in KA-*) ;; *) continue ;; esac
    case "$kind" in
      text)
        ans=$(ask_text "$input") ;;
      longtext:*)
        path="$SRC/${kind#longtext:}"
        if [ ! -f "$path" ]; then bad "$id: long-text file $path missing"; ans=""; else
          local doc; doc=$(cat "$path")
          ans=$(ask_text "${doc}

${input}" 512)
        fi ;;
      image:*)
        path="$SRC/${kind#image:}"
        if [ ! -f "$path" ]; then bad "$id: image file $path missing"; ans=""; else
          ans=$(ask_image "$path" "$input")
        fi ;;
      *) bad "$id: unknown kind $kind"; ans="" ;;
    esac
    if [ -n "$ans" ]; then
      "$JQ" -n -c --arg id "$id" --arg a "$ans" '{id:$id,answer:$a}' >>"$answers"
    else
      bad "$id: no answer recorded"
    fi
  done <"$PROMPTS"
  note "server $label: answers written to $answers"

  # the draft acceptance rate (MTP-on only): the server prints it per request
  if [ "$label" = mtp ]; then
    grep -E "draft acceptance" "$log" >"$ART/acceptance.txt" 2>/dev/null || true
    note "server $label: draft acceptance lines: $(wc -l <"$ART/acceptance.txt" 2>/dev/null || echo 0)"
  fi

  stop_server
  kill "$sampler" 2>/dev/null; wait "$sampler" 2>/dev/null
  # Three numbers, per the budget-measurement rule: the cap; the anonymous-memory peak (the number
  # checked against the system budget, memory the kernel cannot reclaim); and memory.peak labelled as
  # page-cache-inclusive so it is not mistaken for the budget. The oom_kill counter is recorded
  # before and after; only a rise during the run is a breach (it never resets while the box lives).
  local oomk_after
  oomk_after=$(grep '^oom_kill ' "$CG/memory.events" 2>/dev/null)
  oomk_after=${oomk_after##* }   # empty when the line is absent (no awk in the box image)
  # Anonymous peak: read from the debug log's last line, which the sampler rewrites atomically every
  # sample (peak is monotonic, so the last line is the max). The anon-peak file alone can read 0 when
  # the sampler is killed mid-write — run 5's plain phase recorded 0 although its log showed 3.67 GiB.
  # tail is present in the box; parameter expansion takes the value, no sed/awk. Fall back to the file.
  dbg_last="$(tail -1 "$ART/anon-debug-$label.log" 2>/dev/null)"
  anon_val=${dbg_last##*peak=}
  case "$anon_val" in ''|*[!0-9]*) anon_val="$(cat "$anonpeak" 2>/dev/null)" ;; esac
  {
    echo "memory.max=$(cat "$CG/memory.max" 2>/dev/null)"
    echo "anon.peak=${anon_val:-0}"
    echo "memory.peak=$(cat "$CG/memory.peak" 2>/dev/null)  # includes reclaimable page cache"
    echo "memory.current=$(cat "$CG/memory.current" 2>/dev/null)"
    echo "oom_kill.before=${oomk_before:-unreadable}"
    echo "oom_kill.after=${oomk_after:-unreadable}"
  } >"$ART/cgroup-$label.log"
  note "server $label cgroup: $(tr '\n' ' ' <"$ART/cgroup-$label.log")"
  if [ -n "${oomk_before:-}" ] && [ -n "$oomk_after" ] && [ "$oomk_after" -gt "$oomk_before" ] 2>/dev/null; then
    bad "server $label: oom_kill rose during the run ($oomk_before -> $oomk_after); memory was killed"
  fi
  return 0
}

run_server_phase plain || true
run_server_phase mtp --spec-type draft-mtp || true

# the MTP text must be byte-identical to the plain text (check 8 pass condition)
# sha256sum, not diff or cmp: the box image has neither (like awk). The hash is the part before the
# first space; parameter expansion, no cut/sed. Verified in the box: identical and differ both detected.
if [ -f "$ART/m4-answers.jsonl" ] && [ -f "$ART/m4-answers-mtp.jsonl" ]; then
  h1=$(sha256sum "$ART/m4-answers.jsonl"); h1=${h1%% *}
  h2=$(sha256sum "$ART/m4-answers-mtp.jsonl"); h2=${h2%% *}
  if [ "$h1" = "$h2" ]; then
    note "MTP text byte-identical to plain text"
  else
    bad "MTP text differs from plain text (check 8 fails)"
  fi
fi

# --- phase 3: the split-check run (shipping config, text-only, scheduler debug) --------
note "phase 3: split-check run (MTP-on, GGML_SCHED_DEBUG=2, -lv 5)"
SPLIT_LOG="$ART/split-check.log"
export GGML_SCHED_DEBUG=2
start_server "$SPLIT_LOG" "${PLAN_FLAGS[@]}" --spec-type draft-mtp -lv 5
rc=$?
unset GGML_SCHED_DEBUG
if [ $rc -ne 0 ]; then
  bad "split-check server did not become ready (rc=$rc)"
else
  ask_text "The capital of France is" 8 >/dev/null 2>&1 || bad "split-check prompt failed"
  sleep 2
  stop_server
  # require at least one SPLIT line and a nonzero node count (an empty log cannot pass)
  if grep -q "## SPLIT" "$SPLIT_LOG"; then
    note "split-check: SPLIT lines present ($(grep -c '## SPLIT' "$SPLIT_LOG"))"
  else
    bad "split-check: no ## SPLIT lines (check 7 cannot pass)"
  fi
fi

# --- verdict --------------------------------------------------------------------------
note "body done, FAIL=$FAIL"
exit $FAIL