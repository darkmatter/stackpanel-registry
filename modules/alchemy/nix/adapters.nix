# Alchemy v2 adapter resolution and app -> resource derivation helpers.
#
# Concrete providers and `<host>:<framework>` adapters live as standalone Nix
# modules under `./providers/` (or in third-party Stackpanel modules) and
# register into `stackpanel.alchemy.{providers,adapters}`.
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

  # Resolve the adapter definition for an app from:
  #   1. app.deployment.alchemy.construct (explicit override)
  #   2. appFrameworks.<fw>.deployMetadata.alchemy (framework-declared Alchemy metadata)
  #   3. stackpanel.alchemy.adapters."<host>:<fw>" (registry lookup)
  #   4. stackpanel.alchemy.adapters."<host>:<cloudflareAdapter>" (legacy deployMetadata fallback)
  #   5. stackpanel.alchemy.adapters."<host>:worker" (host default fallback, if registered)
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
            props = lib.optionalAttrs (meta ? entrypoint && meta.entrypoint != null) {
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
        else if adapters ? "${host}:worker" then
          adapters."${host}:worker" // { props = { }; }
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
    resolveAppAdapter
    deriveAppResource
    ;
}
