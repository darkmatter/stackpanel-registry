# AWS provider for Alchemy v2.
#
# Authored as a standalone Stackpanel module using the public
# `stackpanel.alchemy.providers.<id>` contract.
{ lib, ... }:
{
  config.stackpanel.alchemy.providers.aws = lib.mapAttrs (_: lib.mkDefault) {
    package = "@alchemy.run/aws";
    namespace = "AWS";
    providersExpr = "AWS.providers()";
    stateExpr = "AWS.state()";
    deployEnvs = { };
  };
}
