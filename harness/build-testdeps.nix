# harness/build-testdeps.nix — Mesa (lavapipe) + vulkan-tools from the FLAKE'S PINNED nixpkgs.
# Prebuilt on cache.nixos.org (no compilation); symlinkJoin merges them into one result dir.
# Use (x570 container or medion): nix build --extra-experimental-features "nix-command flakes" --impure --file harness/build-testdeps.nix
let
  flake = builtins.getFlake (builtins.toString ../.);
  system = "x86_64-linux";
  pkgs = flake.inputs.nixpkgs.legacyPackages.${system};
in
pkgs.symlinkJoin {
  name = "rdna2-test-deps";
  paths = [
    pkgs.mesa # swrast/lavapipe Vulkan driver (ICD under share/vulkan/icd.d)
    pkgs.vulkan-tools # vulkaninfo etc.
  ];
}