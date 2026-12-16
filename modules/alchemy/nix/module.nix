# Standalone Stackpanel module for Alchemy v2.
#
# Combines:
#   - Fixed-point Nix resource graph (`stackpanel.alchemy.resources.*`)
#   - Automatic app -> resource derivation via `appFrameworks.<fw>.deployMetadata`
#   - Pure generate-time TS emitter producing Effect `Context.Service` + `Layer.effect`
#     files and a 100% standalone, zero-Stackpanel `alchemy.run.ts`
#   - shadcn-style selective regeneration (`alchemy:generate --only --overwrite --diff`)
#   - `deployBackends.alchemy.script`, `alchemy:dev` + opt-in `process-compose` service,
#     Studio json-render panels, doctor checks, and ADR-0007 collision assertions.
{
  lib,
  config,
  pkgs ? null,
  isGlobalEval ? false,
  ...
}:
let
  sp = config.stackpanel;
  alchemy = sp.alchemy;
  opts = import ./options.nix { inherit lib config; };
  adaptersLib = import ./adapters.nix { inherit lib; };

  isAlchemyApp =
    app:
    (sp.deployment.enable or true)
    && (app.deployment.enable or false)
    && ((app.deployment.backend or null) == "alchemy");

  apps = lib.filterAttrs (_: isAlchemyApp) (sp.apps or { });

  # Auto-derived resources from apps with `deployment.backend = "alchemy"`.
  derivedAppResources = lib.mapAttrs (
    appName: app:
    adaptersLib.deriveAppResource {
      inherit sp appName app;
      adapters = alchemy.adapters;
      projectName = sp.name or "project";
    }
  ) apps;

  derivedAppOutputs = lib.mapAttrs' (
    appName: _:
    lib.nameValuePair "${appName}Url" (lib.mkDefault (alchemy.lib.out appName "url"))
  ) apps;

  activeResources = lib.filterAttrs (_: r: r.enable) alchemy.resources;

  seedProviders = lib.unique (
    lib.mapAttrsToList (_: r: r.provider) activeResources
    ++ lib.optionals (
      alchemy.stateBackend != "configured"
      && alchemy.stateBackend != "local"
      && alchemy.stateBackend != "hosted"
      && (alchemy.providers ? ${alchemy.stateBackend})
    ) [ alchemy.stateBackend ]
  );

  expandProviders =
    seen: queue:
    if queue == [ ] then
      seen
    else
      let
        head = builtins.head queue;
        rest = builtins.tail queue;
      in
      if builtins.elem head seen then
        expandProviders seen rest
      else
        let
          deps = (alchemy.providers.${head} or { }).dependsOn or [ ];
        in
        expandProviders (seen ++ [ head ]) (rest ++ deps);

  activeProviders = builtins.sort builtins.lessThan (expandProviders [ ] seedProviders);

  enabled = sp.enable && sp.modules.alchemy.enable;
  hasPkgs = !isGlobalEval && pkgs != null;

  workflows =
    if hasPkgs then
      import ./workflows.nix {
        inherit
          lib
          pkgs
          sp
          alchemy
          apps
          activeResources
          activeProviders
          ;
      }
    else
      null;

  panels = import ./ui.nix {
    inherit
      lib
      sp
      alchemy
      apps
      activeResources
      activeProviders
      ;
    inherit (opts) appFields;
  };

  # ADR-0007: fail evaluation if two enabled Alchemy apps claim the same custom domain.
  claimedDomains = lib.concatLists (
    lib.mapAttrsToList (
      appName: app:
      let
        a = app.deployment.alchemy;
      in
      lib.optional (a.domain != null) {
        key = "production:${a.domain}";
        inherit appName;
        domain = a.domain;
        stage = "production";
      }
      ++ lib.optional (a.stagingDomain != null) {
        key = "staging:${a.stagingDomain}";
        inherit appName;
        domain = a.stagingDomain;
        stage = "staging";
      }
    ) apps
  );
  domainsByKey = builtins.groupBy (d: d.key) claimedDomains;
  duplicateDomains = lib.filterAttrs (_: entries: builtins.length entries > 1) domainsByKey;
  duplicateDomainError =
    if duplicateDomains == { } then
      null
    else
      let
        first = builtins.head (lib.attrValues duplicateDomains);
        sample = builtins.head first;
        names = lib.concatStringsSep ", " (map (e: e.appName) first);
      in
      "alchemy: duplicate ${sample.stage} domain '${sample.domain}' claimed by multiple apps: ${names}";

  assertUniqueDomains =
    value:
    if duplicateDomainError != null then throw duplicateDomainError else value;
in
{
  imports = [
    ./providers
    (lib.stackpanel.mkModule {
      name = "alchemy";
      meta = {
        name = "Alchemy";
        description = "Alchemy v2 Effect-native infrastructure, fixed-point resource graph, and shadcn-style scaffolding.";
        icon = "flask-conical";
        category = "deployment";
        version = "0.1.0";
        author = "Darkmatter";
        homepage = "https://v2.alchemy.run/";
      };
      source = {
        type = "registry";
        flakeInput = "alchemy";
        registryId = "alchemy";
      };
      readme = ../README.md;
      defaultEnable = apps != { };
      tags = [
        "alchemy"
        "deploy"
        "cloud"
        "cloudflare"
        "effect"
        "iac"
      ];
      priority = 20;
      configPath = "alchemy";
      configSchema = lib.stackpanel.jsonSchemaFromSpFields opts.studioSettings;
      healthcheckModule = "alchemy";
      appModule = opts.appModule;
      features = {
        files = true;
        scripts = true;
        services = true;
        secrets = true;
        healthchecks = true;
        appModule = true;
      };
      actions = module: lib.optionalAttrs (module.enable && hasPkgs) (assertUniqueDomains workflows.actions);
      inherit panels;
      config = _: {
        stackpanel = lib.mkIf hasPkgs {
          files.entries = workflows.contributions.files.entries;
          scripts = assertUniqueDomains workflows.contributions.scripts;
          services = workflows.contributions.services;
          envs.deploy = workflows.contributions.envs.deploy;
          doctor.alchemy = workflows.contributions.doctor.alchemy;
        };
      };
    })
  ];

  # Keep `stackpanel.alchemy.*` valid even while the module is disabled.
  inherit (opts) options;

  config = {
    # Keep `deployment.backend = "alchemy"` valid even while disabled; publish
    # the executable script only when enabled with pkgs.
    stackpanel.deployBackends.alchemy = {
      label = "Alchemy";
      icon = "flask-conical";
      description = "Effect-native cloud infrastructure via Alchemy v2";
      module = "alchemy";
      nixosService = false;
      script = lib.mkIf (hasPkgs && enabled && (sp.deployment.enable or true)) (
        assertUniqueDomains workflows.backend
      );
    };

    # Populate fixed-point resource graph + outputs from Alchemy-enabled apps
    # using `lib.mkDefault` so user config can augment or override any field.
    stackpanel.alchemy.resources = lib.mkIf (apps != { }) derivedAppResources;
    stackpanel.alchemy.outputs = lib.mkIf (apps != { }) derivedAppOutputs;
  };
}
