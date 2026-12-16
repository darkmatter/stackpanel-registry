# GitHub provider for Alchemy v2.
#
# Authored as a standalone Stackpanel module using the public
# `stackpanel.alchemy.providers.<id>` contract.
{ lib, ... }:
{
  config.stackpanel.alchemy.providers.github = lib.mapAttrs (_: lib.mkDefault) {
    package = "@alchemy.run/github";
    namespace = "GitHub";
    providersExpr = "GitHub.providers()";
    stateExpr = null;
    deployEnvs = { };
  };
}
