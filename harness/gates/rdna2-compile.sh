#!/usr/bin/env bash
# Gate 3: RDNA 2 compile gate (MISSION.md section 3).
# Passes when, on drm-shim navi21 (AMDGPU_GPU_ID=navi21), the backend detects AMD_RDNA2,
# creates every pipeline the Qwen 4 graph needs without error, and no pipeline spills
# registers to memory unless listed in harness/allowed-spills.txt with a reason.
# Records harness/rdna2-pipelines.tsv.
# MILESTONE 0 STUB: fails by design until milestone 2.
echo "RDNA 2 compile gate: NOT IMPLEMENTED (milestone 2). No drm-shim Mesa, no pipeline stats yet."
exit 1