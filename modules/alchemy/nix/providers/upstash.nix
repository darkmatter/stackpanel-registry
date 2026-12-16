# Upstash Redis custom provider for Alchemy v2.
#
# Alchemy v2 ships no upstream Upstash provider, so this module scaffolds a
# standalone Effect v4 `Resource` + `Provider.effect` calling the Upstash API
# directly (`alchemy/providers/upstash-redis.ts`) whenever a resource selects
# `provider = "upstash"`.
{ lib, ... }:
{
  config.stackpanel.alchemy.providers.upstash = lib.mapAttrs (_: lib.mkDefault) {
    package = null;
    localModule = "providers/upstash-redis.ts";
    namespace = "Upstash";
    providersExpr = "Upstash.UpstashRedisProvider()";
    stateExpr = null;
    files = {
      "providers/upstash-redis.ts" = ./ts/upstash-redis.ts;
    };
    deployEnvs = {
      UPSTASH_EMAIL = {
        sops = "/shared/upstash-email";
        required = true;
        description = "Upstash account email used by the UpstashRedis Alchemy provider.";
      };
      UPSTASH_API_KEY = {
        sops = "/shared/upstash-api-key";
        required = true;
        description = "Upstash developer API key used by the UpstashRedis Alchemy provider.";
      };
    };
  };
}
