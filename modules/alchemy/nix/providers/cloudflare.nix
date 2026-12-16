# Cloudflare provider & framework adapters for Alchemy v2.
#
# Authored as a standalone Stackpanel module so external providers follow the
# exact same pattern (`stackpanel.alchemy.providers.<id>` + `adapters."<host>:<fw>"`).
{ lib, ... }:
let
  mkDefaultFields = lib.mapAttrs (_: lib.mkDefault);

  mkWebsite =
    construct:
    mkDefaultFields {
      provider = "cloudflare";
      inherit construct;
      requiredPackages = [
        "@alchemy.run/cloudflare"
        "@alchemy.run/frontend-frameworks"
      ];
    };
in
{
  config.stackpanel.alchemy = {
    providers.cloudflare = mkDefaultFields {
      package = "@alchemy.run/cloudflare";
      namespace = "Cloudflare";
      providersExpr = "Cloudflare.providers()";
      stateExpr = "Cloudflare.state()";
      deployEnvs = {
        CLOUDFLARE_ACCOUNT_ID = {
          sops = "/shared/cloudflare-account-id";
          required = true;
          description = "Cloudflare account ID that owns deployed Workers, Websites, and state.";
        };
        CLOUDFLARE_API_TOKEN = {
          sops = "/shared/cloudflare-api-token";
          required = true;
          description = "Cloudflare API token for Alchemy deployments.";
        };
      };
    };

    adapters = {
      "cloudflare:waku" = mkWebsite "Website.Waku";
      "cloudflare:tanstack-start" = mkWebsite "Website.Vite";
      "cloudflare:nextjs" = mkWebsite "Website.Nextjs";
      "cloudflare:vite" = mkWebsite "Website.Vite";
      "cloudflare:astro" = mkWebsite "Website.Astro";
      "cloudflare:sveltekit" = mkWebsite "Website.SvelteKit";
      "cloudflare:nuxt" = mkWebsite "Website.Nuxt";
      "cloudflare:static-site" = mkWebsite "Website.StaticSite";
      "cloudflare:vinext" = mkWebsite "Website.Vinext";
      "cloudflare:vocs" = mkWebsite "Website.Vocs";
      "cloudflare:foldkit" = mkWebsite "Website.Foldkit";
      "cloudflare:hono" = mkDefaultFields {
        provider = "cloudflare";
        construct = "Worker";
        requiredPackages = [ "@alchemy.run/cloudflare" ];
      };
      "cloudflare:worker" = mkDefaultFields {
        provider = "cloudflare";
        construct = "Worker";
        requiredPackages = [ "@alchemy.run/cloudflare" ];
      };
    };
  };
}
