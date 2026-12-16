{
  description = "Consumer acceptance check for the standalone Alchemy v2 module";

  inputs = {
    stackpanel.url = "github:darkmatter/stackpanel";
    nixpkgs.follows = "stackpanel/nixpkgs";
    alchemy.url = "path:../../modules/alchemy";
  };

  outputs =
    inputs:
    inputs.stackpanel.lib.mkFlake {
      inherit inputs;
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
