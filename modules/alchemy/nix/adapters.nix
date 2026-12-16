# Built-in Alchemy v2 providers, framework adapters, and app -> resource derivation.
#
# External framework and stack modules can extend `stackpanel.alchemy.providers`
# and `stackpanel.alchemy.adapters` with the exact same shape.
{ lib }:
let
  alchemyLib = import ./lib.nix { inherit lib; };

  # Convert `my-web_app` -> `MyWebApp` for Alchemy logical IDs and Effect service names.
  toPascalCase =
    s:
    let
      parts = builtins.filter (p: builtins.isString p && p != "") (builtins.split "[^A-Za-z0-9]+" s);
      cap =
        part:
        let
          first = lib.toUpper (builtins.substring 0 1 part);
          rest = builtins.substring 1 (builtins.stringLength part) part;
        in
        "${first}${rest}";
    in
    lib.concatMapStrings cap parts;

  defaultProviders = {
    cloudflare = {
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

    aws = {
      package = "@alchemy.run/aws";
      namespace = "AWS";
      providersExpr = "AWS.providers()";
      stateExpr = "AWS.state()";
      deployEnvs = { };
    };

    neon = {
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

    github = {
      package = "@alchemy.run/github";
      namespace = "GitHub";
      providersExpr = "GitHub.providers()";
      stateExpr = null;
      deployEnvs = { };
    };
  };

  mkCloudflareWebsite =
    construct:
    {
      provider = "cloudflare";
      inherit construct;
      requiredPackages = [
        "@alchemy.run/cloudflare"
        "@alchemy.run/frontend-frameworks"
      ];
    };

  defaultAdapters = {
    "cloudflare:waku" = mkCloudflareWebsite "Website.Waku";
    "cloudflare:tanstack-start" = mkCloudflareWebsite "Website.Vite";
    "cloudflare:nextjs" = mkCloudflareWebsite "Website.Nextjs";
    "cloudflare:vite" = mkCloudflareWebsite "Website.Vite";
    "cloudflare:astro" = mkCloudflareWebsite "Website.Astro";
    "cloudflare:sveltekit" = mkCloudflareWebsite "Website.SvelteKit";
    "cloudflare:nuxt" = mkCloudflareWebsite "Website.Nuxt";
    "cloudflare:static-site" = mkCloudflareWebsite "Website.StaticSite";
    "cloudflare:vinext" = mkCloudflareWebsite "Website.Vinext";
    "cloudflare:vocs" = mkCloudflareWebsite "Website.Vocs";
    "cloudflare:foldkit" = mkCloudflareWebsite "Website.Foldkit";
    "cloudflare:hono" = {
      provider = "cloudflare";
      construct = "Worker";
      requiredPackages = [ "@alchemy.run/cloudflare" ];
    };
    "cloudflare:worker" = {
      provider = "cloudflare";
      construct = "Worker";
      requiredPackages = [ "@alchemy.run/cloudflare" ];
    };
  };

  # Resolve the adapter definition for an app from:
  #   1. app.deployment.alchemy.construct (explicit override)
  #   2. appFrameworks.<fw>.deployMetadata.alchemy (framework-declared Alchemy metadata)
  #   3. stackpanel.alchemy.adapters."<host>:<fw>" (registry lookup)
  #   4. stackpanel.alchemy.adapters."<host>:<cloudflareAdapter>" (legacy deployMetadata fallback)
  resolveAppAdapter =
    {
      sp,
      adapters,
      appName,
      app,
    }:
    let
      host = lib.defaultTo (sp.deployment.defaultHost or "cloudflare") (app.deployment.host or null);
      fw = sp.appsComputed.${appName}.framework or null;
      meta =
        if fw != null && (sp.appFrameworks ? ${fw}) then
          sp.appFrameworks.${fw}.deployMetadata app
        else
          { };
      alchemyMeta = meta.alchemy or { };
      legacyKey = meta.cloudflareAdapter or null;
      explicitConstruct = app.deployment.alchemy.construct or null;
      explicitProvider = app.deployment.alchemy.provider or null;
      matched =
        if explicitConstruct != null then
          {
            provider = lib.defaultTo host explicitProvider;
            construct = explicitConstruct;
            props = { };
          }
        else if alchemyMeta ? construct then
          {
            provider = alchemyMeta.provider or host;
            inherit (alchemyMeta) construct;
            props = alchemyMeta.props or { };
          }
        else if fw != null && adapters ? "${host}:${fw}" then
          adapters."${host}:${fw}"
          // {
            props =
              lib.optionalAttrs (fw == "vite" && !(meta.ssr or false)) { }
              // lib.optionalAttrs (meta ? entrypoint && meta.entrypoint != null) {
                main = meta.entrypoint;
              };
          }
        else if legacyKey != null && adapters ? "${host}:${legacyKey}" then
          adapters."${host}:${legacyKey}"
          // {
            props = lib.optionalAttrs (meta ? entrypoint && meta.entrypoint != null) {
              main = meta.entrypoint;
            };
          }
        else if host == "cloudflare" then
          adapters."cloudflare:worker" // { props = { }; }
        else
          null;
    in
    matched;

  # Build `env` prop entries from `apps.<app>.env` using `lib.mkDefault` so any
  # fixed-point override in `alchemy.resources.<app>.props.env` wins cleanly.
  deriveAppEnv =
    app:
    let
      envVars = app.env or { };
      isSecret = v: (v.secret or false) || ((v.sops or null) != null && (v.sops or "") != "");
    in
    lib.mapAttrs (
      key: var:
      let
        fallback =
          if (var.value or null) != null then
            var.value
          else if (var.defaultValue or null) != null then
            var.defaultValue
          else
            "";
        expr =
          if isSecret var then
            alchemyLib.redacted (alchemyLib.envDefault key "")
          else
            alchemyLib.envDefault key fallback;
      in
      lib.mkDefault expr
    ) envVars;

  # Build a default `alchemy.resources.<appName>` module contribution from an app.
  deriveAppResource =
    {
      sp,
      adapters,
      projectName,
      appName,
      app,
    }:
    let
      adapter = resolveAppAdapter {
        inherit
          sp
          adapters
          appName
          app
          ;
      };
      appAlchemy = app.deployment.alchemy;
      appPath =
        let
          p = app.path or "";
        in
        if p == null || p == "" then "apps/${appName}" else p;
      logicalId =
        if appAlchemy.logicalId != null then appAlchemy.logicalId else toPascalCase appName;
      baseName =
        if appAlchemy.workerName != null then appAlchemy.workerName else "${projectName}-${appName}";
      domainExpr =
        if appAlchemy.domain == null && appAlchemy.stagingDomain == null then
          null
        else
          alchemyLib.byStage (
            lib.optionalAttrs (appAlchemy.domain != null) {
              production = appAlchemy.domain;
            }
            // lib.optionalAttrs (appAlchemy.stagingDomain != null) {
              staging = appAlchemy.stagingDomain;
            }
          );
      compatProps = lib.optionalAttrs (adapter != null && adapter.provider == "cloudflare") {
        compatibility = {
          date = lib.mkDefault appAlchemy.compatibilityDate;
          flags = lib.mkDefault appAlchemy.compatibilityFlags;
        };
      };
      envProps = deriveAppEnv app;
    in
    lib.optionalAttrs (adapter != null) {
      enable = lib.mkDefault true;
      kind = lib.mkDefault "app";
      app = lib.mkDefault appName;
      provider = lib.mkDefault adapter.provider;
      construct = lib.mkDefault adapter.construct;
      id = lib.mkDefault logicalId;
      codegen = lib.mkDefault appAlchemy.codegen;
      props =
        (lib.mapAttrs (_: lib.mkDefault) (adapter.props or { }))
        // {
          rootDir = lib.mkDefault appPath;
          name = lib.mkDefault (
            alchemyLib.template [
              "${baseName}-"
              alchemyLib.stage
            ]
          );
        }
        // lib.optionalAttrs (domainExpr != null) {
          domain = lib.mkDefault domainExpr;
        }
        // compatProps
        // lib.optionalAttrs (envProps != { }) {
          env = envProps;
        };
    };
in
{
  inherit
    toPascalCase
    defaultProviders
    defaultAdapters
    resolveAppAdapter
    deriveAppResource
    ;
}
