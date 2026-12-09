#!/usr/bin/env bash
# Gate 6: rehearsal gate (MISSION.md section 3). Runs in a Medion box, RTX 2080 8 GB, 24 GiB cap.
# Passes when: model loads with the plan's exact flags; all known-answer prompts correct at
# temperature 0; KL divergence vs processor-only reference under harness/thresholds.md;
# long-context prompt finds buried fact; image prompts read with projector on processor;
# no op outside routed experts falls back to processor; MTP speculative decoding matches
# non-speculative text and its draft acceptance rate is recorded.
# MILESTONE 0 STUB: fails by design until milestone 4.
echo "rehearsal gate: NOT IMPLEMENTED (milestone 4). No build, no model in Medion /cache yet."
exit 1