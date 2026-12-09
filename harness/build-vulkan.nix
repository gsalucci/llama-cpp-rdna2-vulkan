# harness/build-vulkan.nix — build the pinned llama.cpp with Vulkan, WITHOUT the web UI.
# Why: the web UI derivation fetches sources from github/npmjs (llama-chat, npm packages),
# which are not in MISSION.md's download allowlist. useWebUi=false keeps the closure inside
# the allowlist (nixpkgs + cache.nixos.org only). Milestone 7 will fold this into flake.nix.
# Use: nix build --extra-experimental-features "nix-command flakes" --impure --file harness/build-vulkan.nix
let
  flake = builtins.getFlake (builtins.toString ../.);
  system = "x86_64-linux";
in
flake.legacyPackages.${system}.llamaPackages.llama-cpp.override {
  useVulkan = true;
  useRocm = false;
  useWebUi = false;
}