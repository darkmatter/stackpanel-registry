# Pure Nix unit tests (nixtest) for modules/alchemy/nix/{lib,adapters,module}.nix.
{
  lib,
  pkgs,
  inputs,
  stackpanelOptions,
}:
let
  alchemyLib = import (inputs.alchemy.outPath + "/nix/lib.nix") { inherit lib; };
  adaptersLib = import (inputs.alchemy.outPath + "/nix/adapters.nix") { inherit lib; };
  sdk = inputs.stackpanel.lib;
  alchemyModule = inputs.alchemy.stackpanelModules.default;

  evalConsumer =
    {
      isGlobalEval ? false,
      extra ? { },
    }:
    (lib.evalModules {
      modules = [
        (inputs.stackpanel.outPath + "/nix/stackpanel")
        (sdk.normalizeModule alchemyModule)
        {
          stackpanel.enable = true;
          stackpanel.name = "unit-test";
        }
        extra
      ];
      specialArgs = {
        inherit isGlobalEval;
        pkgs = if isGlobalEval then null else pkgs;
        inputs = inputs.stackpanel.inputs // {
          alchemy = inputs.alchemy;
        };
        lib = lib // {
          stackpanel = sdk;
        };
        inherit (pkgs.stdenv.hostPlatform) system;
        self = {
          outPath = inputs.stackpanel.outPath;
        };
        localFlake = null;
      };
    }).config.stackpanel;

  # Helper resource handle whose `props` would abort if `sanitize` wasn't lazy.
  lazyResource = {
    _alchemy = "resourceRef";
    resource = "uploads";
    props = abort "sanitize forced sibling resource props!";
    out = alchemyLib.mkResourceOut "uploads";
  };

  globalSp = evalConsumer {
    isGlobalEval = true;
    extra = {
      stackpanel.modules.alchemy.enable = true;
      stackpanel.apps.web = {
        path = "apps/web";
        deployment = {
          enable = true;
          backend = "alchemy";
          host = "cloudflare";
        };
      };
    };
  };

  disabledSp = evalConsumer {
    extra = {
      stackpanel.modules.alchemy.enable = lib.mkForce false;
      stackpanel.alchemy.devEnable = true;
      stackpanel.apps.web = {
        path = "apps/web";
        deployment = {
          enable = true;
          backend = "alchemy";
          host = "cloudflare";
        };
      };
    };
  };

  duplicateDomainSp = evalConsumer {
    extra = {
      stackpanel.modules.alchemy.enable = true;
      stackpanel.apps = {
        web = {
          path = "apps/web";
          deployment = {
            enable = true;
            backend = "alchemy";
            host = "cloudflare";
            alchemy.domain = "dup.example.com";
          };
        };
        web2 = {
          path = "apps/web2";
          deployment = {
            enable = true;
            backend = "alchemy";
            host = "cloudflare";
            alchemy.domain = "dup.example.com";
          };
        };
      };
    };
  };

  # Evaluate the bundled default providers/adapters through the real module graph.
  defaultSp = evalConsumer {
    extra.stackpanel.modules.alchemy.enable = true;
  };
  defaultAdapters = defaultSp.alchemy.adapters;

  # Verify a third-party published provider + single-field override of a default provider merges cleanly.
  customProviderSp = evalConsumer {
    extra = {
      stackpanel.modules.alchemy.enable = true;
      stackpanel.alchemy.providers = {
        neon.namespace = "NeonDb";
        supabase = {
          package = "@myorg/alchemy-supabase";
          namespace = "Supabase";
          providersExpr = "Supabase.providers()";
        };
      };
    };
  };

  # Verify custom scaffolded providers (`upstash`, `aws-ec2`) register files,
  # deployEnvs, and transitively expand `dependsOn` (aws-ec2 -> aws).
  customScaffoldProvidersSp = evalConsumer {
    extra = {
      stackpanel.modules.alchemy.enable = true;
      stackpanel.alchemy = {
        codegenMode = "auto";
        resources = {
          cache = {
            provider = "upstash";
            construct = "UpstashRedis";
            props.name = "unit-cache";
          };
          box = {
            provider = "aws-ec2";
            construct = "Ec2Instance";
            props.name = "unit-box";
          };
        };
      };
    };
  };

  # Test adapter resolution precedence across all 4 tiers.
  resolveFor =
    {
      framework ? null,
      deployMeta ? _: { },
      host ? "cloudflare",
      explicitConstruct ? null,
    }:
    adaptersLib.resolveAppAdapter {
      sp = {
        deployment.defaultHost = "cloudflare";
        appsComputed.web.framework = framework;
        appFrameworks = lib.optionalAttrs (framework != null) {
          ${framework}.deployMetadata = deployMeta;
        };
      };
      adapters = defaultAdapters;
      appName = "web";
      app = {
        path = "apps/web";
        deployment = {
          inherit host;
          alchemy = {
            construct = explicitConstruct;
            provider = null;
          };
        };
      };
    };

  derivedResource = adaptersLib.deriveAppResource {
    sp = {
      deployment.defaultHost = "cloudflare";
      appsComputed.web.framework = "waku";
      appFrameworks.waku.deployMetadata = _: { };
    };
    adapters = defaultAdapters;
    projectName = "acme";
    appName = "web";
    app = {
      path = "apps/web";
      env = {
        SECRET_KEY = {
          sops = "/shared/secret";
          secret = false;
        };
        PUBLIC_URL = {
          value = "https://acme.test";
          secret = false;
          sops = null;
        };
      };
      deployment = {
        host = "cloudflare";
        alchemy = {
          construct = null;
          provider = null;
          logicalId = null;
          workerName = null;
          domain = "acme.test";
          stagingDomain = null;
          compatibilityDate = "2026-05-12";
          compatibilityFlags = [ "nodejs_compat" ];
          codegen = null;
        };
      };
    };
  };

  # Walk an option tree and return any option whose `declarationPositions` has
  # a non-absolute file path (which causes nixd-attrset-eval to abort on
  # URIForFile::canonicalize).
  isAbsPath = p: builtins.isString p && builtins.substring 0 1 p == "/";
  badDeclarationPaths =
    path: node:
    if node ? _type && node._type == "option" then
      let
        bad = builtins.filter (p: !(isAbsPath (p.file or ""))) (node.declarationPositions or [ ]);
        self = lib.optional (bad != [ ]) { inherit path bad; };
        sub =
          if node.type ? getSubOptions then
            let
              s = builtins.tryEval (node.type.getSubOptions [ ]);
            in
            if s.success && builtins.isAttrs s.value then
              badDeclarationPaths (path ++ [ "<name>" ]) s.value
            else
              [ ]
          else
            [ ];
      in
      self ++ sub
    else if builtins.isAttrs node then
      builtins.concatLists (
        map (k: badDeclarationPaths (path ++ [ k ]) node.${k}) (
          builtins.filter (k: k != "_module") (builtins.attrNames node)
        )
      )
    else
      [ ];

  deployEnvSubOptions =
    (stackpanelOptions.alchemy.providers.type.getSubOptions [ ]).deployEnvs.type.getSubOptions [ ];
in
[
  {
    name = "lib.sanitize short-circuits on resourceRef without forcing sibling props";
    actual = alchemyLib.sanitize {
      env.UPLOADS = lazyResource;
      env.BUCKET = lazyResource.out.bucketName;
      env.CUSTOM = lazyResource.out "nested.key";
    };
    expected = {
      env = {
        UPLOADS = {
          _alchemy = "resourceRef";
          resource = "uploads";
        };
        BUCKET = {
          _alchemy = "output";
          resource = "uploads";
          path = [ "bucketName" ];
        };
        CUSTOM = {
          _alchemy = "output";
          resource = "uploads";
          path = [
            "nested"
            "key"
          ];
        };
      };
    };
  }
  {
    name = "lib constructors produce tagged pure-data AST nodes";
    actual = alchemyLib.sanitize {
      secret = alchemyLib.redacted (alchemyLib.envDefault "API_KEY" "");
      domain = alchemyLib.byStage {
        production = "example.com";
        default = null;
      };
      name = alchemyLib.template [
        "app-"
        alchemyLib.stage
      ];
      raw = alchemyLib.raw "1 + 1";
    };
    expected = {
      secret = {
        _alchemy = "redacted";
        value = {
          _alchemy = "env";
          name = "API_KEY";
          fallback = "";
        };
      };
      domain = {
        _alchemy = "byStage";
        cases = {
          production = "example.com";
          default = null;
        };
      };
      name = {
        _alchemy = "template";
        parts = [
          "app-"
          { _alchemy = "stage"; }
        ];
      };
      raw = {
        _alchemy = "raw";
        code = "1 + 1";
      };
    };
  }
  {
    name = "adapters.toPascalCase handles hyphens and underscores";
    actual = map adaptersLib.toPascalCase [
      "web"
      "my-web_app"
      "docs-v2"
    ];
    expected = [
      "Web"
      "MyWebApp"
      "DocsV2"
    ];
  }
  {
    name = "adapters.resolveAppAdapter precedence: explicit construct overrides framework";
    actual = (resolveFor {
      framework = "waku";
      explicitConstruct = "Website.Vite";
    }).construct;
    expected = "Website.Vite";
  }
  {
    name = "adapters.resolveAppAdapter precedence: deployMetadata.alchemy overrides registry";
    actual = (resolveFor {
      framework = "waku";
      deployMeta = _: {
        alchemy = {
          provider = "cloudflare";
          construct = "Website.StaticSite";
        };
      };
    }).construct;
    expected = "Website.StaticSite";
  }
  {
    name = "adapters.resolveAppAdapter maps waku to Cloudflare Website.Waku";
    actual = (resolveFor { framework = "waku"; }).construct;
    expected = "Website.Waku";
  }
  {
    name = "adapters.resolveAppAdapter falls back to legacy cloudflareAdapter";
    actual = (resolveFor {
      framework = "custom-fw";
      deployMeta = _: {
        cloudflareAdapter = "nextjs";
      };
    }).construct;
    expected = "Website.Nextjs";
  }
  {
    name = "adapters.deriveAppResource marks SOPS env vars redacted and plain vars literal";
    actual = {
      construct = derivedResource.construct.content;
      secret = derivedResource.props.env.SECRET_KEY.content;
      public = derivedResource.props.env.PUBLIC_URL.content;
    };
    expected = {
      construct = "Website.Waku";
      secret = {
        _alchemy = "redacted";
        value = {
          _alchemy = "env";
          name = "SECRET_KEY";
          fallback = "";
        };
      };
      public = {
        _alchemy = "env";
        name = "PUBLIC_URL";
        fallback = "https://acme.test";
      };
    };
  }
  {
    name = "module evaluates cleanly under isGlobalEval = true without pkgs";
    actual = {
      enabled = globalSp.modules.alchemy.enable;
      hasBackend = globalSp.deployBackends ? alchemy;
      scriptNull = globalSp.deployBackends.alchemy.script == null;
      hasWebResource = globalSp.alchemy.resources ? web;
    };
    expected = {
      enabled = true;
      hasBackend = true;
      scriptNull = true;
      hasWebResource = true;
    };
  }
  {
    name = "disabled module leaks no scripts, services, actions, or backend executable";
    actual = {
      enabled = disabledSp.modules.alchemy.enable;
      scriptNull = disabledSp.deployBackends.alchemy.script == null;
      noActions = disabledSp.modules.alchemy.actions == { };
      noDevService = !(disabledSp.services ? alchemy-dev);
      noAlchemyScripts = builtins.filter (n: lib.hasPrefix "alchemy:" n) (builtins.attrNames disabledSp.scripts) == [ ];
    };
    expected = {
      enabled = false;
      scriptNull = true;
      noActions = true;
      noDevService = true;
      noAlchemyScripts = true;
    };
  }
  {
    name = "ADR-0007: duplicate production domain across apps fails evaluation";
    actual = (builtins.tryEval duplicateDomainSp.deployBackends.alchemy.script).success;
    expected = false;
  }
  {
    name = "standalone provider modules allow single-field overrides and custom provider additions";
    actual = {
      neonPackage = customProviderSp.alchemy.providers.neon.package;
      neonNamespace = customProviderSp.alchemy.providers.neon.namespace;
      hasSupabase = customProviderSp.alchemy.providers ? supabase;
      hasCloudflare = customProviderSp.alchemy.providers ? cloudflare;
    };
    expected = {
      neonPackage = "@alchemy.run/neon";
      neonNamespace = "NeonDb";
      hasSupabase = true;
      hasCloudflare = true;
    };
  }
  {
    name = "nixd: every alchemy and app deployment.alchemy option has absolute declarationPositions";
    actual =
      badDeclarationPaths [ "alchemy" ] stackpanelOptions.alchemy
      ++ badDeclarationPaths [ "apps" "<name>" "deployment" "alchemy" ]
        (stackpanelOptions.apps.type.getSubOptions [ ]).deployment.alchemy;
    expected = [ ];
  }
  {
    name = "nixd: provider deployEnvs exposes typed submodule options";
    actual = builtins.sort builtins.lessThan (
      builtins.filter (k: k != "_module") (builtins.attrNames deployEnvSubOptions)
    );
    expected = [
      "defaultValue"
      "description"
      "key"
      "required"
      "secret"
      "sops"
      "value"
    ];
  }
  {
    name = "bundled providers include aws, aws-ec2, cloudflare, docker, github, neon, and upstash";
    actual = builtins.sort builtins.lessThan (builtins.attrNames defaultSp.alchemy.providers);
    expected = [
      "aws"
      "aws-ec2"
      "cloudflare"
      "docker"
      "github"
      "neon"
      "upstash"
    ];
  }
  {
    name = "custom providers scaffold local files, contribute deployEnvs, and expand dependsOn";
    actual = {
      hasUpstashFile = customScaffoldProvidersSp.files.entries ? "alchemy/providers/upstash-redis.ts";
      hasEc2File = customScaffoldProvidersSp.files.entries ? "alchemy/providers/ec2-instance.ts";
      hasLifecycleFile = customScaffoldProvidersSp.files.entries ? "alchemy/providers/ec2-lifecycle.ts";
      hasUpstashEmail = customScaffoldProvidersSp.envs.deploy ? UPSTASH_EMAIL;
      hasUpstashApiKey = customScaffoldProvidersSp.envs.deploy ? UPSTASH_API_KEY;
      awsEc2DependsOn = customScaffoldProvidersSp.alchemy.providers.aws-ec2.dependsOn;
    };
    expected = {
      hasUpstashFile = true;
      hasEc2File = true;
      hasLifecycleFile = true;
      hasUpstashEmail = true;
      hasUpstashApiKey = true;
      awsEc2DependsOn = [ "aws" ];
    };
  }
]
