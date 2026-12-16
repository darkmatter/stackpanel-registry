# Alchemy v2 Module for Stackpanel

Declarative [Alchemy v2](https://v2.alchemy.run/) orchestration, fixed-point resource graph, Effect `Service`/`Layer` scaffolding, and Studio panels.

## Philosophy

- **Ejecting = removing Stackpanel.** Generated files (`alchemy.run.ts`, `alchemy/resources/*.ts`) are plain, committed Alchemy v2 + Effect v4 TypeScript with zero `@stackpanel/*` runtime imports so CI runs `bunx alchemy deploy ./alchemy.run.ts` without Nix.
- **Fixed point in Nix → Effect `Layer` graph in TypeScript.** Declare resources in `stackpanel.alchemy.resources.*` (or let `apps.<app>.framework.*` derive them automatically) and reference outputs via `res.db.out.connectionUri` without manual ordering. Shared resources compile into Effect `Context.Service` + `Layer.effect` (auto-memoized and statically typechecked).
- **`shadcn`-style selective regeneration.** By default (`alchemy.codegenMode = "explicit"`), run `alchemy:generate` to materialize missing files, preview diffs (`--diff`), or regenerate one target (`--only resources/web --overwrite`) without clobbering files you refactored. Opt specific targets into `"auto"` to keep them synced on shell entry.

## Minimal Usage

```nix
# .stack/config.nix
{ config, ... }:
let
  a = config.alchemy.lib;
  res = config.alchemy.resources;
in
{
  modules.alchemy.enable = true;

  apps.web = {
    path = "apps/web";
    framework.waku.enable = true;
    env.BETTER_AUTH_SECRET = {
      sops = "/shared/better-auth-secret";
      required = true;
    };
    deployment = {
      enable = true;
      backend = "alchemy";
      host = "cloudflare";
      alchemy.domain = "example.com";
    };
  };

  alchemy = {
    stateBackend = "cloudflare";
    devEnable = true; # registers opt-in `alchemy-dev` process-compose service

    resources = {
      uploads = {
        provider = "cloudflare";
        construct = "R2.Bucket";
        id = "Uploads";
      };

      web.props.env = {
        UPLOADS = res.uploads;
        DATABASE_URL = a.redacted res.db.out.connectionUri;
      };
    };
  };
}
```

Then scaffold and deploy:

```sh
alchemy:generate                     # create missing files (never clobbers edited files)
alchemy:generate --diff              # preview changes from .stack/config.nix
alchemy:generate --only resources/web --overwrite
alchemy:plan staging
stack deploy web
alchemy:dev                          # live local dev loop
```

## Publishing Reusable Stacks & Framework Adapters

External Stackpanel modules plug directly into the fixed point without touching this module:

- **`stackpanel.alchemy.providers.<id>`** — register an Alchemy v2 provider package, `providersExpr`, optional `stateExpr`, and conditional `deployEnvs`.
- **`stackpanel.alchemy.adapters."<host>:<framework>"`** — map a framework module to an Alchemy construct (e.g. `Website.Waku`). Framework modules may also emit `deployMetadata.alchemy = { provider, construct, props }`.
- **`stackpanel.alchemy.resources.<id>`** — contribute resources (with `lib.mkDefault`) into the consumer's fixed-point graph.
