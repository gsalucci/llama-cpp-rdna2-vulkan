# harness/build-m2.nix — Mesa 26.3.1 (amdgpu drm-shim + RADV + lavapipe) + vulkan-tools.
#
# Why: milestone 2 compiles the fork's Vulkan backend for RDNA 2 (gfx1030/navi21) without an
# RDNA 2 card. The amdgpu drm-shim (libamdgpu_noop_drm_shim.so) makes RADV initialise as if a
# navi21 chip were present (AMDGPU_GPU_ID=navi21); device properties, features and pipeline
# compiles are real, every submission is a no-op. vulkan-tools provides vulkaninfo to dump the
# resulting device profile. See MISSION.md milestone 2 + Mesa src/amd/drm-shim/README.md.
#
# nixpkgs' mesa derivation does not expose the meson `tools` option, so overrideDerivation
# appends -Dtools=drm-shim. The default vulkanDrivers already include amd (RADV) + swrast.
#
# Use (Medion, nixos/nix): nix build --extra-experimental-features "nix-command flakes" --impure --file harness/build-m2.nix
let
  flake = builtins.getFlake (toString ../.);
  system = "x86_64-linux";
  pkgs = flake.inputs.nixpkgs.legacyPackages.${system};
  mesaDrmShim = pkgs.mesa.overrideDerivation (drv: {
    mesonFlags = drv.mesonFlags ++ [ "-Dtools=drm-shim" ];
  });
in
pkgs.symlinkJoin {
  name = "rdna2-m2-deps";
  paths = [ mesaDrmShim pkgs.vulkan-tools ];
}