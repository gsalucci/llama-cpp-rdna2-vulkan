#!/usr/bin/env bash
# Build the milestone-2 dependency closure (Mesa amdgpu drm-shim + RADV + lavapipe + vulkan-tools).
# Runs on Medion (nixos/nix). Quoting is handled here so the box command stays simple.
set -euo pipefail
cd "$(dirname "$0")/.."
nix build --extra-experimental-features "nix-command flakes" --impure \
  --file harness/build-m2.nix -o result-m2 --print-build-logs
echo "M2_DEPS_RESULT=$(readlink -f result-m2)"
ls result-m2/bin/vulkaninfo result-m2/lib/libamdgpu_noop_drm_shim.so result-m2/share/vulkan/icd.d/