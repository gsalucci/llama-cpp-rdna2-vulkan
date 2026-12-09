#!/usr/bin/env bash
# Gate 7: flake gate (MISSION.md section 3). Runs in x570 container AND Medion box.
# Passes when: nix flake check passes (runs no-ROCm, correctness, RDNA 2 compile gates,
# hermetic); nix build .#default yields llama-server, llama-cli, llama-bench wrapped to the
# flake's own Mesa RADV (VK_DRIVER_FILES -> flake radeon_icd); apps.doctor runs under drm-shim.
# MILESTONE 0 STUB: fails by design until milestone 7.
echo "flake gate: NOT IMPLEMENTED (milestone 7). Flake extensions not written yet."
exit 1