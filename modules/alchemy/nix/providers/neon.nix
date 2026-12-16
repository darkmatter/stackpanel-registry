# Neon provider for Alchemy v2.
#
# Authored as a standalone Stackpanel module using the public
# `stackpanel.alchemy.providers.<id>` contract.
{ lib, ... }:
{
  config.stackpanel.alchemy.providers.neon = lib.mapAttrs (_: lib.mkDefault) {
    package = "@alchemy.run/neon";
    namespace = "Neon";
    providersExpr = "Neon.providers()";
    stateExpr = null;
    deployEnvs = {
      NEON_API_KEY = {
        sops = "/shared/neon-api-key";
        required = true;
        description = "Neon API key used by Alchemy to provision Postgres projects.";
      };
    };
  };
}
