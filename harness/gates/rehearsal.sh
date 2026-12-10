#!/usr/bin/env bash
# Gate 6: rehearsal gate (MISSION.md section 3, MISSION.md:213-224; milestone 4).
#
# Thin driver on x570; the fat body (harness/rehearsal-body.sh) runs inside the Medion box
# (pod m4, --gpu, RTX 2080 8 GB, system cap 20 GiB). The driver:
#   1. fails loudly while the divergence threshold is unset (harness/thresholds.md);
#   2. launches ONE detached GPU run of the body and polls it to completion (bounded, never
#      an infinite wait);
#   3. samples the card host-side around the run (nvidia-smi is not executable in the box image,
#      so the driver reads it over ssh; baseline before launch, peak during);
#   4. pulls the artifacts (m4-artifacts/, a git-ignored path in the box);
#   5. applies the nine checks' pass rules on x570 and prints the verdict.
#
# House conventions (harness/gates/correctness.sh): bash with `set -u`; inputs located by
# environment override, then recorded path files, then a glob, then an actionable FAIL; a fail
# flag accumulated across checks; gate on exit codes, never on a pipe (MISSION.md:83).
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
RUNDIR="$ROOT/rdna2/gate-runs/$STAMP"
mkdir -p "$RUNDIR"

# --- knobs (environment override, then defaults) ------------------------------------------
BOX_HOST="${REHEARSAL_BOX_HOST:-medion}"
BOX_POD="${REHEARSAL_BOX_POD:-m4}"
BODY="$ROOT/harness/rehearsal-body.sh"
MATCHER="$ROOT/harness/match-answers.ts"
PROMPTS="$ROOT/harness/known-answers/prompts.tsv"
THRESHOLDS="$ROOT/harness/thresholds.md"
ALLOWLIST="$ROOT/harness/allowed-cpu-ops.txt"
CARD_BUDGET_MIB="${REHEARSAL_CARD_BUDGET_MIB:-7168}"        # 7.0 GiB, owner target (2026-12-09)
SYS_BUDGET_MIB="${REHEARSAL_SYS_BUDGET_MIB:-19073}"         # 20 GB decimal = 18.6 GiB, owner target
POLL_SECONDS="${REHEARSAL_POLL_SECONDS:-30}"
POLL_MAX="${REHEARSAL_POLL_MAX:-14400}"                     # bounded wait, 4 hours

fail=0
say() { printf 'rehearsal: %s\n' "$*"; }
bad() { printf 'rehearsal: FAIL: %s\n' "$*" | tee -a "$RUNDIR/verdict.txt" >&2; fail=1; }

# --- 1. the frozen threshold must be set --------------------------------------------------
# thresholds.md:14 — gates that use the threshold must fail until it is set. The frozen value
# lives on a line "Frozen threshold: <number>" written when milestone 4 freezes it.
if [ ! -f "$THRESHOLDS" ]; then
  bad "harness/thresholds.md missing"; exit 1
fi
if grep -q 'NOT YET SET' "$THRESHOLDS"; then
  bad "divergence threshold is NOT YET SET (harness/thresholds.md); run the threshold derivation first"
  exit 1
fi
THRESH_LINE="$(grep -E '^Frozen threshold:' "$THRESHOLDS" | head -n1)"
if [ -z "$THRESH_LINE" ]; then
  bad "no 'Frozen threshold:' line in harness/thresholds.md; freeze the threshold first"
  exit 1
fi
THRESH="${THRESH_LINE#Frozen threshold: }"
THRESH="${THRESH%%[!0-9.eE+-]*}"
case "$THRESH" in
  ''|*[!0-9.eE+-]*) bad "frozen threshold is not a number: [$THRESH]"; exit 1 ;;
esac
say "threshold = $THRESH (p99 KL divergence, card run vs processor-only reference)"

if [ ! -f "$BODY" ]; then bad "body script $BODY missing"; exit 1; fi
if [ ! -f "$MATCHER" ]; then bad "matcher $MATCHER missing"; exit 1; fi
if [ ! -f "$PROMPTS" ]; then bad "prompt set $PROMPTS missing"; exit 1; fi

# --- 2. card baseline, then launch the body detached --------------------------------------
# nvidia-smi is not executable in the box image, so the driver samples the card over ssh on the
# medion host. Baseline is read before launch; foreign processes are recorded so the delta can be
# attributed to the model.
card_used() { ssh "$BOX_HOST" 'nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits' 2>/dev/null | tr -d ' '; }
card_apps() { ssh "$BOX_HOST" 'nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader' 2>/dev/null; }

BASE_MIB="$(card_used)"
if [ -z "$BASE_MIB" ]; then bad "cannot read card baseline over ssh to $BOX_HOST"; exit 1; fi
card_apps >"$RUNDIR/card-apps-before.txt"
say "card baseline ${BASE_MIB} MiB; compute apps before:"
sed 's/^/  /' "$RUNDIR/card-apps-before.txt"

LAUNCH_OUT="$(box --host "$BOX_HOST" --pod "$BOX_POD" --gpu --detach bash harness/rehearsal-body.sh 2>&1)"
LAUNCH_RC=$?
printf '%s\n' "$LAUNCH_OUT" >"$RUNDIR/launch.log"
if [ $LAUNCH_RC -ne 0 ]; then
  bad "box launch failed (exit $LAUNCH_RC):"; printf '%s\n' "$LAUNCH_OUT" >&2
  exit 1
fi
RUN_ID="$(printf '%s\n' "$LAUNCH_OUT" | sed -nE 's/^run ([0-9]{8}-[0-9]{6}-[a-z0-9]+)$/\1/p' | head -n1)"
if [ -z "$RUN_ID" ]; then
  bad "could not parse the run id from the launch output"; cat "$RUNDIR/launch.log" >&2
  exit 1
fi
say "launched body run $RUN_ID on $BOX_HOST/$BOX_POD"

# --- 3. sample the card while the run proceeds, poll to completion (bounded) --------------
# Per boxd-25 (2026-12-10): the gate must self-protect against foreign processes. If a process not
# from my closure appears on the card, mark the run INVALID (not a code FAIL). The boxd session cannot
# reserve the card or kill foreign processes on a relayed message; the driver checks host-side.
PEAK_MIB="$BASE_MIB"
INVALID=0
waited=0
STATE=""
while :; do
  STATE="$(box log "$RUN_ID" --host "$BOX_HOST" --pod "$BOX_POD" --state 2>/dev/null)"
  case "$STATE" in *state=ended*) break ;; esac
  u="$(card_used)"
  case "$u" in ''|*[!0-9]*) ;; *) [ "$u" -gt "$PEAK_MIB" ] && PEAK_MIB="$u" ;; esac
  # Foreign-process self-protection (boxd-25): every compute app on the card during the run must be
  # one of the body's own tools (llama-server for the server phases, llama-perplexity for run C);
  # any other process makes the card measurement unattributable -> INVALID.
  # Limitation: a foreign process also named llama-server or llama-perplexity is indistinguishable
  # by name; the baseline recording (card-apps-before.txt) is what makes that visible after the fact.
  apps="$(card_apps)"
  if [ -n "$apps" ]; then
    foreign="$(printf '%s\n' "$apps" | grep -vE 'llama-(server|perplexity)')"
    if [ -n "$foreign" ]; then
      INVALID=1
      say "WARNING: foreign process on card detected; marking run INVALID"
      printf '%s\n' "$foreign" >>"$RUNDIR/foreign-processes.txt"
    fi
  fi
  if [ "$waited" -ge "$POLL_MAX" ]; then
    bad "poll timeout after ${POLL_MAX}s; run $RUN_ID state [$STATE] (a timeout is a FAIL, never an infinite wait)"
    break
  fi
  sleep "$POLL_SECONDS"
  waited=$((waited + POLL_SECONDS))
done

case "$STATE" in
  *state=ended*)
    RUN_EXIT="$(printf '%s\n' "$STATE" | sed -nE 's/.*exit=([0-9]+).*/\1/p')"
    say "run $RUN_ID ended, exit ${RUN_EXIT:-unknown}"
    ;;
  *)
    bad "run $RUN_ID did not end within the poll budget (state [$STATE])"
    ;;
esac
card_apps >"$RUNDIR/card-apps-after.txt"
CARD_DELTA=$((PEAK_MIB - BASE_MIB))
say "card peak ${PEAK_MIB} MiB, baseline ${BASE_MIB} MiB, model-attributable delta ${CARD_DELTA} MiB (budget ${CARD_BUDGET_MIB} MiB)"

# --- 4. pull the artifacts ----------------------------------------------------------------
# box pull nests under the last path component: pulling m4-artifacts --to DIR puts files at DIR/m4-artifacts/.
ART="$RUNDIR/pulled"
mkdir -p "$ART"
box pull m4-artifacts --host "$BOX_HOST" --pod "$BOX_POD" --to "$ART" >"$RUNDIR/pull.log" 2>&1
PULL_RC=$?
if [ $PULL_RC -ne 0 ]; then
  bad "artifact pull failed (exit $PULL_RC):"; cat "$RUNDIR/pull.log" >&2
fi
# The pulled content lives at $ART/m4-artifacts/
ART="$ART/m4-artifacts"
if [ ! -d "$ART" ]; then
  bad "pulled artifacts directory missing ($ART/m4-artifacts not found after pull)"; exit 1
fi

# The body's own fail flag (it checked the in-box items: KL block presence, SPLIT lines, the
# MTP byte-comparison, lazy-read, oom_kill). A non-zero body exit is a FAIL on its own.
if [ -f "$ART/body.log" ] && [ "$fail" -eq 0 ]; then
  : # body.log only written on a bad() line; presence is not itself a failure
fi
BODY_FAIL_LOG="$ART/body.log"
# -s (non-empty), not -f: the body pre-creates body.log empty at startup, so existence is not a
# failure — only recorded failures (bad() lines) make it non-empty. Run 5 proved this: a clean
# check set still failed on the empty log's existence.
if [ -s "$BODY_FAIL_LOG" ]; then
  bad "the body reported a failure (see $BODY_FAIL_LOG):"; sed 's/^/  /' "$BODY_FAIL_LOG" >&2
fi

# --- 5. the nine checks, on x570 ----------------------------------------------------------
# Check 1 (model loads): implied by the server runs reaching ready and serving; the body fails
# loudly if a server never becomes ready, which lands in body.log above.

# The matcher's own self-test first: the matching rules (prompts.tsv:24-25) are checked on synthetic
# cases before any real answer is judged, so a broken matcher cannot pass the gate by accident.
if node "$MATCHER" --self-test >"$RUNDIR/matcher-selftest.log" 2>&1; then
  say "matcher self-test: PASS"
else
  bad "matcher self-test: FAIL (see $RUNDIR/matcher-selftest.log)"; sed 's/^/  /' "$RUNDIR/matcher-selftest.log" >&2
fi

# Check 3 (known answers): the matcher applies prompts.tsv:24-25 literally and exits 0 only if
# every prompt passes. Gate on its exit code.
if [ -f "$ART/m4-answers.jsonl" ]; then
  if node "$MATCHER" "$ART/m4-answers.jsonl" >"$RUNDIR/match-answers.log" 2>&1; then
    say "check 3 (known answers): PASS"
  else
    bad "check 3 (known answers): matcher failed (see $RUNDIR/match-answers.log)"; sed 's/^/  /' "$RUNDIR/match-answers.log" >&2
  fi
else
  bad "check 3: m4-answers.jsonl not pulled (the plain server run produced no answers)"
fi

# Check 8 (MTP text byte-identical to plain): cmp the two answer files.
if [ -f "$ART/m4-answers.jsonl" ] && [ -f "$ART/m4-answers-mtp.jsonl" ]; then
  if cmp -s "$ART/m4-answers.jsonl" "$ART/m4-answers-mtp.jsonl"; then
    say "check 8 (MTP byte-identical): PASS"
  else
    bad "check 8: MTP text differs from plain text"
  fi
else
  bad "check 8: missing answer file(s) for the MTP comparison"
fi
# the draft acceptance rate is recorded (not a pass gate; recorded for thresholds.md)
if [ -f "$ART/acceptance.txt" ]; then
  say "check 8: draft acceptance lines recorded ($(wc -l <"$ART/acceptance.txt") requests)"
else
  say "check 8: no acceptance.txt (recorded absence)"
fi

# Check 4 (divergence threshold): the KL statistics block must be present, and the card run's
# 99.0% KLD (p99) must stay under the frozen threshold. The tool exits 0 even on failure, so the
# block is parsed, not the exit code.
RUNC="$ART/run-c-kld.log"
if [ -f "$RUNC" ]; then
  if grep -q "KL divergence statistics" "$RUNC"; then
    # the 99.0% line: "99.0% KLD = <value>" (perplexity.cpp prints the percentile table)
    P99="$(grep -E '99\.0%' "$RUNC" | sed -nE 's/.*99\.0%[^0-9]*([0-9.eE+-]+).*/\1/p' | head -n1)"
    if [ -z "$P99" ]; then
      bad "check 4: could not parse the 99.0% KLD value from $RUNC"
    else
      say "check 4: run C p99 KLD = $P99, threshold = $THRESH"
      # compare as decimals with awk (x570 has awk); p99 must be < threshold
      if awk -v p="$P99" -v t="$THRESH" 'BEGIN{exit !(p < t)}'; then
        say "check 4 (divergence): PASS"
      else
        bad "check 4: run C p99 KLD $P99 is not under the threshold $THRESH"
      fi
    fi
  else
    bad "check 4: KL divergence statistics block absent from run-c-kld.log (the tool exits 0 on failure; the block is the signal)"
  fi
else
  bad "check 4: run-c-kld.log not pulled"
fi

# Check 7 (split counts): at least one ## SPLIT line and a nonzero node count; every
# processor-side node (backend bracket lists CPU, not Vulkan) must be in the frozen allowlist.
# The log format (from probe run 20261210-010721-6b90): lines have a timestamp prefix, and the
# backend bracket is truncated to 5 characters ("Vulkan0" -> "[Vulka", "CPU" -> "[  CPU").
SPLIT="$ART/split-check.log"
if [ -f "$SPLIT" ]; then
  NSPLIT="$(grep -c '## SPLIT' "$SPLIT")"
  if [ "$NSPLIT" -eq 0 ]; then
    bad "check 7: no ## SPLIT lines in split-check.log (an empty log cannot pass)"
  else
    # Extract processor-side nodes: lines with " D node #" and a first backend bracket "[  CPU".
    # Pattern proven against the probe: awk matches /\[[ ]*(Vulka|CPU|NULL)/ for the bracket,
    # extracts the node name between "): " and " (". The allowlist is name-plus-reason.
    if [ ! -f "$ALLOWLIST" ]; then
      # first gate run derives the allowlist: record every processor-side node for review, do not
      # silently pass. This is the derivation run; freeze the file with an EVIDENCE entry.
      awk '/ D node #/ {
        if (match($0, /\[[ ]*(CPU|Vulkan0|NULL)/)) {
          be = substr($0, RSTART, RLENGTH)
          gsub(/[\[ ]/, "", be)
          if (be == "CPU" && match($0, /\): /)) {
            start = RSTART + 3
            rest = substr($0, start)
            if (match(rest, /\s\(/)) {
              name = substr(rest, 1, RSTART - 1)
              gsub(/^[ \t]+/, "", name)
              print name
            }
          }
        }
      }' "$SPLIT" | sed -E 's/-[0-9]+$//' | sort -u >"$RUNDIR/derived-cpu-nodes.txt" 2>/dev/null
      bad "check 7: allowlist $ALLOWLIST absent — this is the derivation run; processor-side nodes recorded in $RUNDIR/derived-cpu-nodes.txt, review and freeze with an EVIDENCE entry"
    else
      # every processor-side node name must match a pattern in the allowlist
      missing=0
      while IFS= read -r node; do
        [ -z "$node" ] && continue
        # Match against the allowlist: each line is <pattern><TAB><reason>, and the node must match the pattern
        if ! awk -F'\t' -v n="$node" '/^[^#]/ { if (n ~ $1) { found=1; exit 0 } } END{exit !found}' "$ALLOWLIST" 2>/dev/null; then
          bad "check 7: processor-side node [$node] is not in the frozen allowlist $ALLOWLIST"
          missing=1
        fi
      done < <(awk '/ D node #/ {
        if (match($0, /\[[ ]*(CPU|Vulkan0|NULL)/)) {
          be = substr($0, RSTART, RLENGTH)
          gsub(/[\[ ]/, "", be)
          if (be == "CPU" && match($0, /\): /)) {
            start = RSTART + 3
            rest = substr($0, start)
            if (match(rest, /\s\(/)) {
              name = substr(rest, 1, RSTART - 1)
              gsub(/^[ \t]+/, "", name)
              print name
            }
          }
        }
      }' "$SPLIT" | sed -E 's/-[0-9]+$//' | sort -u)
      [ "$missing" -eq 0 ] && say "check 7 (split counts): PASS ($NSPLIT SPLIT lines, all processor-side nodes allowed)"
    fi
  fi
else
  bad "check 7: split-check.log not pulled"
fi

# Check 2 (card memory): model-attributable delta under the 7.0 GiB budget. Whole-card usage and
# llama.cpp's logger device total are recorded separately (the logger has no peak field).
if [ "$CARD_DELTA" -ge "$CARD_BUDGET_MIB" ]; then
  bad "check 2: card delta ${CARD_DELTA} MiB is not under the ${CARD_BUDGET_MIB} MiB (7.0 GiB) budget"
else
  say "check 2 (card memory): PASS — delta ${CARD_DELTA} MiB under ${CARD_BUDGET_MIB} MiB"
fi
# llama.cpp's own device total, recorded (milestone 5 reads the compute buffers from it)
for lbl in plain mtp; do
  if [ -f "$ART/memory-$lbl.log" ]; then
    say "check 2: device totals for $lbl recorded in memory-$lbl.log"
  fi
done

# System memory (the cgroup figures the body recorded): the anonymous-memory peak (memory the
# kernel cannot reclaim) is the number checked against the system budget; memory.peak counts
# reclaimable page cache and is labelled as such. oom_kill must not have risen during the run.
for lbl in plain mtp; do
  CG="$ART/cgroup-$lbl.log"
  [ -f "$CG" ] || { bad "system memory: cgroup-$lbl.log not pulled"; continue; }
  ANON="$(sed -nE 's/^anon\.peak=([0-9]+)/\1/p' "$CG")"
  OOM_B="$(sed -nE 's/^oom_kill\.before=([0-9]+)/\1/p' "$CG")"
  OOM_A="$(sed -nE 's/^oom_kill\.after=([0-9]+)/\1/p' "$CG")"
  MAXB="$(sed -nE 's/^memory\.max=([0-9]+)/\1/p' "$CG")"
  say "system memory ($lbl): cap ${MAXB:-?} bytes, anon.peak ${ANON:-?} bytes, oom_kill ${OOM_B:-?}->${OOM_A:-?}"
  # Sanity: a running server always has nonzero anonymous memory. An empty or zero reading means the
  # sampler read nothing and the measurement is invalid — never treat it as "0, safely under budget".
  # Run 5's plain phase recorded 0 while its debug log showed a real 3.67 GiB peak.
  if [ -z "$ANON" ]; then
    bad "system memory ($lbl): anon.peak unreadable; measurement invalid"
  elif [ "$ANON" -le 0 ]; then
    bad "system memory ($lbl): anon.peak $ANON bytes — a running server always has nonzero anonymous memory; the sampler read nothing, measurement invalid"
  else
    ANON_MIB=$((ANON / 1048576))
    if [ "$ANON_MIB" -ge "$SYS_BUDGET_MIB" ]; then
      bad "system memory ($lbl): anon.peak ${ANON_MIB} MiB is not under the ${SYS_BUDGET_MIB} MiB (20 GB) budget"
    fi
  fi
  if [ -n "$OOM_B" ] && [ -n "$OOM_A" ] && [ "$OOM_A" -gt "$OOM_B" ]; then
    bad "system memory ($lbl): oom_kill rose during the run ($OOM_B -> $OOM_A); memory was killed"
  fi
done

# --- verdict ------------------------------------------------------------------------------
# INVALID is not a code FAIL: the run's checks may all pass, but a foreign process on the card
# makes the memory numbers unattributable, so the run cannot certify the gate. Exit stays
# non-zero so no pipeline can read it as a pass.
if [ "$INVALID" -eq 1 ]; then
  fail=1
  say "INVALID: a foreign process was on the card during the run; the measurement is not attributable (see foreign-processes.txt)"
fi
{
  echo "rehearsal gate: stamp $STAMP"
  echo "  threshold      = $THRESH"
  echo "  run id         = $RUN_ID"
  echo "  card delta     = ${CARD_DELTA} MiB (budget ${CARD_BUDGET_MIB})"
  echo "  artifacts      = $ART"
  if [ "$INVALID" -eq 1 ]; then
    echo "VERDICT: INVALID (foreign process on the card during the run)"
  elif [ "$fail" -eq 0 ]; then
    echo "VERDICT: PASS"
  else
    echo "VERDICT: FAIL"
  fi
} | tee -a "$RUNDIR/verdict.txt"

say "logs and artifacts under $RUNDIR"
exit $fail