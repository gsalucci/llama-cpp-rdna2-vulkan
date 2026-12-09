#!/usr/bin/env bash
# Gate 1: no-ROCm gate (MISSION.md section 3).
# Passes when the flake's runtime closure (nix path-info -r) contains no path matching
# rocm|hip|hsa|amdgpu-pro. Runs in an x570 container (nixos/nix, --memory 8g --cpus 8).
# MILESTONE 0 STUB: fails by design until milestone 7 delivers the flake.
echo "no-ROCm gate: NOT IMPLEMENTED (milestone 7). Flake closure not inspectable yet."
echo "Required check: nix path-info -r on packages.default closure | grep -Ei 'rocm|hip|hsa|amdgpu-pro' must be empty."
exit 1