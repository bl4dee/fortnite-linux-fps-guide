{
  description = "Fortnite on NixOS: Epic Games Launcher wrapper with FPS optimizations";

  outputs = _: {
    nixosModules.default = import ./examples/fortnite-launcher.nix;
  };
}
