{
  description = "Consumer acceptance, nixtest unit, and namaka snapshot checks for the standalone Alchemy v2 module";

  inputs = {
    stackpanel.url = "github:darkmatter/stackpanel";
    nixpkgs.follows = "stackpanel/nixpkgs";
    alchemy.url = "path:../../modules/alchemy";
  };

  outputs =
    inputs:
    inputs.stackpanel.lib.mkFlake {
      inherit inputs;
      flake = {
        # Loaded by `namaka check` / `namaka review` (see namaka.toml).
        snapshots = inputs.stackpanel.inputs.namaka.lib.load {
          src = ./snapshots;
          inputs =
            let
              pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
              inherit (inputs.nixpkgs) lib;
              eval = inputs.self.legacyPackages.x86_64-linux;
            in
            {
              inherit lib;
              sp = eval.stackpanelFullConfig;
              state = eval.stackpanelSerializable;
            };
        };
      };
      perSystem =
        {
          lib,
          pkgs,
          config,
          ...
        }:
        {
          checks.alchemy = import ./check.nix {
            inherit lib pkgs inputs;
            inherit (config) legacyPackages;
          };
        };
    };
}
