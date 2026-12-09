#!/usr/bin/env bash
# Gate 4: memory plan gate (MISSION.md section 3). Runs on x570 (no container needed for the calculator).
# Passes when harness/memplan.ts for the chosen build, 131072 tokens of context, the vision
# projector in system memory (--no-mmproj-offload) and the offload split fits:
# card memory <= 7.0 GiB, process system memory <= 24 GiB.
# MILESTONE 0 STUB: fails by design until milestone 3.
echo "memory plan gate: NOT IMPLEMENTED (milestone 3). harness/memplan.ts does not exist yet."
exit 1