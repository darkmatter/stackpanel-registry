{ config, ... }:
let
  a = config.alchemy.lib;
  res = config.alchemy.resources;
in
{
  enable = true;
  name = "alchemy-demo";

  modules.alchemy.enable = true;

  apps.web = {
    path = "apps/web";
    env = {
      BETTER_AUTH_SECRET = {
        sops = "/shared/better-auth-secret";
        required = true;
      };
      PUBLIC_URL = {
        value = "https://example.com";
      };
    };
    deployment = {
      enable = true;
      backend = "alchemy";
      host = "cloudflare";
      alchemy = {
        construct = "Website.Waku";
        domain = "example.com";
        stagingDomain = "staging.example.com";
      };
    };
  };

  alchemy = {
    stateBackend = "cloudflare";
    codegenMode = "explicit";
    codegen.targets."resources/db" = "auto";
    devEnable = true;
    devAutoStart = false;
    devStage = "dev";

    resources = {
      db = {
        kind = "component";
        provider = "neon";
        construct = "NeonProject";
        id = "Postgres";
        props = {
          region = "aws-us-east-1";
          pgVersion = 17;
        };
      };

      uploads = {
        provider = "cloudflare";
        construct = "R2.Bucket";
        id = "Uploads";
      };

      web.props = {
        env = {
          UPLOADS = res.uploads;
          DATABASE_URL = a.redacted res.db.out.connectionUri;
        };
      };
    };

    outputs.dbUrl = res.db.out.connectionUri;
  };
}
