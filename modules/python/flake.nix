{
  description = "Python language environment for the project dev shell.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    # Its CPython patches must apply to this nixpkgs and to Stackpanel's nixpkgs 25.11 baseline.
    nixpkgs-python.url = "github:cachix/nixpkgs-python/dde364e3951d3ed35db9674dec1035171a5bedc2";
    nixpkgs-python.inputs.nixpkgs.follows = "nixpkgs";

    # Use the workspace reader and builders locked together by the backend set.
    pyproject-build-systems.url = "github:pyproject-nix/build-system-pkgs";
    pyproject-build-systems.inputs.nixpkgs.follows = "nixpkgs";
    uv2nix.follows = "pyproject-build-systems/uv2nix";
    pyproject-nix.follows = "pyproject-build-systems/pyproject-nix";
  };

  outputs =
    {
      nixpkgs-python,
      uv2nix,
      pyproject-nix,
      pyproject-build-systems,
      ...
    }:
    {
      stackpanelModuleMeta.followsNixpkgs = true;
      stackpanelModules.default = import ./nix/module.nix {
        inherit nixpkgs-python uv2nix pyproject-nix pyproject-build-systems;
      };
    };
}
