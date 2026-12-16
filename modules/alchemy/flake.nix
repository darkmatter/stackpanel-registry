{
  description = "Alchemy v2 infrastructure, fixed-point resource graph, Effect Layer scaffolding, and Studio panels for Stackpanel";

  outputs =
    { ... }:
    {
      stackpanelModules.default = import ./nix/module.nix;
      stackpanelModuleMeta.followsNixpkgs = false;
    };
}
