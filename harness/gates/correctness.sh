#!/usr/bin/env bash
# Gate 2: correctness gate (MISSION.md section 3).
# Passes when test-backend-ops -b Vulkan0 passes for every op/type/shape the Qwen 4 graph
# uses (harness/qwen4-ops.txt, built in milestone 1), on lavapipe, with
# GGML_VK_DISABLE_COOPMAT=1 GGML_VK_DISABLE_COOPMAT2=1.
# MILESTONE 0 STUB: fails by design until milestone 1.
echo "correctness gate: NOT IMPLEMENTED (milestone 1). harness/qwen4-ops.txt does not exist yet."
exit 1