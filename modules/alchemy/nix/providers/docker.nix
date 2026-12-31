# Docker provider for Alchemy v2.
#
# Authored as a standalone Stackpanel module using the public
# `stackpanel.alchemy.providers.<id>` contract.
{ lib, ... }:
{
  config.stackpanel.alchemy.providers.docker = lib.mapAttrs (_: lib.mkDefault) {
    package = "@alchemy.run/docker";
    namespace = "Docker";
    providersExpr = "Docker.providers()";
    stateExpr = null;
    requiredPackages = [ "@alchemy.run/docker" ];
    deployEnvs = { };
  };
}
