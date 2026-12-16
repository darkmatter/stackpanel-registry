# Option definitions for the standalone Alchemy v2 module.
#
# Exposes:
#   - `stackpanel.alchemy.*` (configPath = "alchemy"):
#       * core settings (outputDir, entrypoint, runner, state, codegen, dev, stages)
#       * extensible registries (providers, adapters)
#       * fixed-point resource graph (resources.<id>, outputs.<name>)
#       * pure symbolic AST helpers (lib)
#   - `stackpanel.apps.<app>.deployment.alchemy.*` (via appModule)
{ lib, config, ... }:
let
  sp = config.stackpanel;
  alchemyLib = import ./lib.nix { inherit lib; };
  adaptersLib = import ./adapters.nix { inherit lib; };
  field = lib.stackpanel.spField;

  codegenPolicyType = lib.types.enum [
    "explicit"
    "auto"
    "once"
    "off"
  ];

  # Schema-friendly top-level settings projected into Studio's Config form.
  studioSettings = {
    outputDir = field.string {
      index = 1;
      default = "alchemy";
      description = "Directory for generated Alchemy resource files (committed to git for CI).";
      example = "alchemy";
    };
    entrypoint = field.string {
      index = 2;
      default = "alchemy.run.ts";
      description = "Root Alchemy v2 stack entrypoint relative to the project root.";
      example = "alchemy.run.ts";
    };
    runner = field.string {
      index = 3;
      default = "bun";
      description = "JavaScript runtime used to invoke the local Alchemy CLI (`bun` or `node`).";
      example = "bun";
    };
    stateBackend = field.string {
      index = 4;
      default = "configured";
      description = "Alchemy state backend (`configured`, `cloudflare`, `local`, `aws`, or `hosted`).";
      example = "cloudflare";
    };
    defaultProfile = field.string {
      index = 5;
      optional = true;
      description = "Default Alchemy auth profile passed via `--profile` when not overridden by a stage.";
      example = "default";
    };
    codegenMode = field.string {
      index = 6;
      default = "explicit";
      description = "Default scaffold generation policy (`explicit` shadcn-style, `auto` on shell entry, `once`, or `off`).";
      example = "explicit";
    };
    devEnable = field.bool {
      index = 7;
      default = false;
      description = "Register an `alchemy-dev` process-compose service alongside the `alchemy:dev` script.";
    };
    devAutoStart = field.bool {
      index = 8;
      default = false;
      description = "Auto-start `alchemy-dev` when running `dev`. Keep false to avoid silently provisioning cloud resources.";
    };
    devStage = field.string {
      index = 9;
      default = "dev";
      description = "Stage passed to `alchemy dev --stage` by `alchemy:dev` and `alchemy-dev`.";
      example = "dev";
    };
  };

  stageSubmodule =
    { name, ... }:
    {
      options = {
        name = lib.mkOption {
          type = lib.types.str;
          default = if name == "prod" then "production" else name;
          description = "Alchemy `--stage` value for this environment.";
        };
        profile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Alchemy `--profile` override for this stage.";
        };
        sopsEnv = lib.mkOption {
          type = lib.types.str;
          default = name;
          description = "SOPS env namespace (e.g. `dev`, `staging`, `prod`) loaded before deploy.";
        };
        protectDestroy = lib.mkOption {
          type = lib.types.bool;
          default = name == "prod" || name == "production";
          description = "Refuse destructive Studio/CLI destroy actions on this stage unless explicitly forced.";
        };
        detectDrift = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Pass `--detect-drift` on deploys to this stage.";
        };
        adopt = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Pass `--adopt` on deploys to this stage.";
        };
      };
    };

  deployEnvSubmodule =
    { name, ... }:
    {
      options = {
        key = lib.mkOption {
          type = lib.types.str;
          default = name;
          description = "Environment variable name exposed in `stackpanel.envs.deploy`. Defaults to the attribute key.";
          example = "CLOUDFLARE_API_TOKEN";
        };
        required = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether deploy-time validation fails when this variable is missing.";
        };
        secret = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether the variable value is sensitive (implied when `sops` is set).";
        };
        value = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Literal non-secret value for this deploy env variable.";
        };
        sops = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "SOPS reference of the form `/group/name` (e.g. `/shared/neon-api-key`).";
          example = "/shared/neon-api-key";
        };
        defaultValue = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Fallback value used when neither `value` nor `sops` resolves.";
        };
        description = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Human-readable description of this deploy-time environment variable.";
        };
      };
    };

  providerSubmodule =
    { name, ... }:
    {
      options = {
        package = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "NPM package providing this Alchemy v2 provider (e.g. `@alchemy.run/cloudflare`). Null for local scaffolded providers that set `localModule`.";
        };
        localModule = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Path relative to `alchemy.outputDir` of a scaffolded custom provider module (e.g. `providers/upstash-redis.ts`).";
        };
        namespace = lib.mkOption {
          type = lib.types.str;
          default = adaptersLib.toPascalCase name;
          description = "TypeScript namespace alias used in `import * as <namespace> from <package|localModule>`.";
        };
        providersExpr = lib.mkOption {
          type = lib.types.str;
          description = "TypeScript expression returning the provider Layer (e.g. `Cloudflare.providers()` or `Upstash.UpstashRedisProvider()`).";
        };
        stateExpr = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Optional TypeScript expression returning this provider's state Layer (e.g. `Cloudflare.state()`).";
        };
        dependsOn = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Provider IDs whose Layers must be provided to this provider via `Layer.provideMerge(...)` (e.g. `[\"aws\"]` for custom AWS providers).";
        };
        files = lib.mkOption {
          type = lib.types.attrsOf lib.types.path;
          default = { };
          description = "Standalone TypeScript files scaffolded under `alchemy.outputDir` when this provider is active (e.g. `providers/upstash-redis.ts`).";
        };
        requiredPackages = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "NPM packages expected in the workspace when this provider is active (e.g. `@distilled.cloud/aws`).";
        };
        deployEnvs = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule deployEnvSubmodule);
          default = { };
          description = "Deploy-time env variable declarations contributed to `stackpanel.envs.deploy` when this provider is active.";
        };
      };
    };

  adapterSubmodule = lib.types.submodule {
    options = {
      provider = lib.mkOption {
        type = lib.types.str;
        description = "Provider ID from `stackpanel.alchemy.providers` (e.g. `cloudflare`, `aws`).";
      };
      construct = lib.mkOption {
        type = lib.types.str;
        description = "Export path on the provider namespace (e.g. `Website.Waku`, `Website.Nextjs`, `Worker`).";
      };
      requiredPackages = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "NPM packages expected in the workspace when using this adapter.";
      };
    };
  };

  importSpecType = lib.types.submodule {
    options = {
      from = lib.mkOption {
        type = lib.types.str;
        description = "Module specifier to import from.";
      };
      namespace = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Namespace import (`import * as <namespace> from ...`).";
      };
      named = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Named imports (`import { a, b } from ...`).";
      };
      default = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Default import identifier.";
      };
    };
  };

  # Fixed-point resource submodule.
  # Every entry carries read-only `_alchemy = "resourceRef"`, `resource = name`,
  # and `out` so any other resource can reference `res.<id>` or `res.<id>.out.<attr>`
  # without forcing this resource's own `props`.
  resourceSubmodule =
    { name, ... }:
    {
      options = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Include this resource in the generated Alchemy stack.";
        };
        kind = lib.mkOption {
          type = lib.types.enum [
            "resource"
            "app"
            "component"
          ];
          default = "resource";
          description = "Resource classification (`app`, `component`, or `resource`).";
        };
        app = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Associated Stackpanel app ID when derived from `stackpanel.apps.<app>`.";
        };
        provider = lib.mkOption {
          type = lib.types.str;
          description = "Provider ID from `stackpanel.alchemy.providers` (e.g. `cloudflare`, `neon`, `aws`).";
        };
        construct = lib.mkOption {
          type = lib.types.str;
          description = "Alchemy construct path on the provider namespace (e.g. `Website.Waku`, `R2Bucket`, `NeonProject`).";
        };
        id = lib.mkOption {
          type = lib.types.str;
          default = adaptersLib.toPascalCase name;
          description = "Alchemy logical ID passed as the first argument to the construct.";
        };
        namespace = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Optional `Alchemy.Namespace.push(...)` wrapper around this resource.";
        };
        service = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Force emitting an Effect `Context.Service` + `Layer.effect` (null = automatic whenever another resource depends on this one or kind != app).";
        };
        props = lib.mkOption {
          type = lib.types.attrsOf lib.types.anything;
          default = { };
          description = "Alchemy construct props. Values may use `alchemy.lib` expressions (`res.<id>`, `res.<id>.out.<attr>`, `a.redacted`, `a.byStage`, `a.env`, `a.template`, `a.raw`).";
        };
        extraImports = lib.mkOption {
          type = lib.types.listOf importSpecType;
          default = [ ];
          description = "Extra TypeScript imports required by raw expressions or custom constructs.";
        };
        codegen = lib.mkOption {
          type = lib.types.nullOr codegenPolicyType;
          default = null;
          description = "Per-resource codegen policy override (`explicit`, `auto`, `once`, `off`). Null inherits `alchemy.codegen.mode`.";
        };
        emit = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Optional custom TypeScript file/template path for published complex components.";
        };
        extraFiles = lib.mkOption {
          type = lib.types.attrsOf lib.types.path;
          default = { };
          description = "Additional support files scaffolded under `<outputDir>/resources/` alongside a custom emitted component.";
        };

        # Fixed-point symbolic handle fields (readOnly + internal).
        _alchemy = lib.mkOption {
          type = lib.types.str;
          default = "resourceRef";
          readOnly = true;
          internal = true;
        };
        resource = lib.mkOption {
          type = lib.types.str;
          default = name;
          readOnly = true;
          internal = true;
        };
        out = lib.mkOption {
          type = lib.types.unspecified;
          default = alchemyLib.mkResourceOut name;
          readOnly = true;
          internal = true;
        };
      };
    };

  # Per-app SpFields (reused by `panels.mkPanelFromSpFields` for the `app:deployment` Studio tab).
  appFields = {
    domain = field.string {
      index = 1;
      optional = true;
      description = "Production custom domain for this app (e.g. `example.com`).";
      example = "example.com";
    };
    stagingDomain = field.string {
      index = 2;
      optional = true;
      description = "Staging custom domain for this app (e.g. `staging.example.com`).";
      example = "staging.example.com";
    };
    workerName = field.string {
      index = 3;
      optional = true;
      description = "Base physical resource name prefix (stage is appended automatically). Defaults to `<project>-<app>`.";
      example = "my-app-web";
    };
    logicalId = field.string {
      index = 4;
      optional = true;
      description = "Alchemy logical ID for this app resource. Defaults to PascalCase app name.";
      example = "Web";
    };
    entrypoint = field.string {
      index = 5;
      optional = true;
      description = "Optional per-app Alchemy entrypoint override (when this app owns its own `alchemy.run.ts`).";
      example = "apps/web/alchemy.run.ts";
    };
    stage = field.string {
      index = 6;
      optional = true;
      description = "Per-app `--stage` override.";
      example = "production";
    };
    profile = field.string {
      index = 7;
      optional = true;
      description = "Per-app `--profile` override.";
      example = "prod";
    };
    compatibilityDate = field.string {
      index = 8;
      default = "2026-05-12";
      description = "Cloudflare Workers compatibility date.";
      example = "2026-05-12";
    };
    provider = field.string {
      index = 9;
      optional = true;
      description = "Explicit Alchemy provider override (defaults to app `deployment.host`).";
      example = "cloudflare";
    };
    construct = field.string {
      index = 10;
      optional = true;
      description = "Explicit Alchemy construct override (e.g. `Website.Waku`, `Website.Vite`, `Worker`).";
      example = "Website.Waku";
    };
  };

  # Explicit option attributes (rather than `lib.mapAttrs`) preserve source
  # positions (`unsafeGetAttrPos`) so nixd can resolve declaration URIs and
  # go-to-definition without hitting `<unknown-file>` paths.
  appModule =
    { name, ... }:
    {
      _file = ./options.nix;
      options.deployment.alchemy = {
        domain = field.asOption appFields.domain;
        stagingDomain = field.asOption appFields.stagingDomain;
        workerName = field.asOption appFields.workerName;
        logicalId = field.asOption appFields.logicalId;
        entrypoint = field.asOption appFields.entrypoint;
        stage = field.asOption appFields.stage;
        profile = field.asOption appFields.profile;
        compatibilityDate = field.asOption appFields.compatibilityDate;
        provider = field.asOption appFields.provider;
        construct = field.asOption appFields.construct;
        include = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Repeatable `--include` FQN/logical-ID globs passed when deploying just this app via `stack deploy <app>`.";
          example = [ "Web" ];
        };
        exclude = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Repeatable `--exclude` FQN globs for this app.";
        };
        compatibilityFlags = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "nodejs_compat" ];
          description = "Cloudflare Workers compatibility flags.";
        };
        codegen = lib.mkOption {
          type = lib.types.nullOr codegenPolicyType;
          default = null;
          description = "Per-app scaffold codegen policy (`explicit`, `auto`, `once`, `off`). Null inherits `alchemy.codegen.mode`.";
        };
      };
    };
in
{
  inherit
    studioSettings
    appFields
    appModule
    ;

  # Explicit option attributes preserve file/line/column `declarationPositions`
  # for nixd (VS Code / Zed) hover, completion, and go-to-definition.
  options.stackpanel.alchemy = {
    outputDir = field.asOption studioSettings.outputDir;
    entrypoint = field.asOption studioSettings.entrypoint;
    defaultProfile = field.asOption studioSettings.defaultProfile;
    devEnable = field.asOption studioSettings.devEnable;
    devAutoStart = field.asOption studioSettings.devAutoStart;
    devStage = field.asOption studioSettings.devStage;
    runner = lib.mkOption {
      type = lib.types.enum [
        "bun"
        "node"
      ];
      default = "bun";
      description = studioSettings.runner.description;
    };
    stateBackend = lib.mkOption {
      type = lib.types.enum [
        "configured"
        "cloudflare"
        "local"
        "aws"
        "hosted"
      ];
      default = "configured";
      description = studioSettings.stateBackend.description;
    };
    codegenMode = lib.mkOption {
      type = codegenPolicyType;
      default = "explicit";
      description = studioSettings.codegenMode.description;
    };

      codegen = {
        targets = lib.mkOption {
          type = lib.types.attrsOf codegenPolicyType;
          default = { };
          description = ''
            Per-target codegen policy overrides keyed by target ID (`entrypoint`,
            `resources/<id>`). Values: `explicit` (shadcn-style on-demand),
            `auto` (synced via `stackpanel.files.entries`), `once` (generate if missing),
            or `off`.
          '';
          example = {
            entrypoint = "once";
            "resources/db" = "auto";
            "resources/web" = "explicit";
          };
        };
      };

      dev = {
        profile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Optional `--profile` passed to `alchemy dev`.";
        };
        extraArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra flags appended to `alchemy dev`.";
        };
      };

      stages = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule stageSubmodule);
        default = {
          dev = {
            name = "dev";
            sopsEnv = "dev";
            protectDestroy = false;
          };
          staging = {
            name = "staging";
            sopsEnv = "staging";
            protectDestroy = false;
          };
          prod = {
            name = "production";
            sopsEnv = "prod";
            protectDestroy = true;
          };
        };
        description = "Stage/environment definitions mapping Stackpanel environments to Alchemy `--stage`, `--profile`, and safety flags.";
      };

      providers = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule providerSubmodule);
        default = { };
        description = "Extensible Alchemy v2 provider registry. Default providers are imported from `./providers/`; external modules add providers here.";
      };

      adapters = lib.mkOption {
        type = lib.types.attrsOf adapterSubmodule;
        default = { };
        description = "Extensible `<host>:<framework>` adapter registry mapping frameworks to Alchemy v2 constructs. Default adapters are imported from `./providers/`.";
      };

      resources = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule resourceSubmodule);
        default = { };
        description = ''
          Fixed-point Alchemy resource graph. Apps with `deployment.backend = "alchemy"`
          and published stack modules populate entries here with `lib.mkDefault`.
          Reference other resources via `config.stackpanel.alchemy.resources.<id>` or
          `.out.<attr>`.
        '';
      };

      outputs = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
        description = "Stack outputs returned from `Alchemy.Stack(...)`. Values may reference `config.stackpanel.alchemy.resources.<id>.out.<attr>`.";
      };

      envLoader = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Emit an env-loader preamble in `alchemy.run.ts` (for projects loading SOPS scopes via `@gen/env` before providers initialize).";
        };
        importFrom = lib.mkOption {
          type = lib.types.str;
          default = "@gen/env";
          description = "Module specifier exporting the env loader.";
        };
        snippet = lib.mkOption {
          type = lib.types.lines;
          default = ''
            import { loaders } from "@gen/env";
            await loaders.deploy({ inject: true, validate: true });
          '';
          description = "TypeScript preamble emitted at the top of `alchemy.run.ts` when `envLoader.enable = true`.";
        };
      };

      lib = lib.mkOption {
        type = lib.types.unspecified;
        default = alchemyLib;
        readOnly = true;
        internal = true;
        description = "Pure symbolic AST helpers (`ref`, `out`, `redacted`, `env`, `envDefault`, `byStage`, `stage`, `template`, `raw`).";
      };
    };
}
