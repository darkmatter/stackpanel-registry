import { describe, expect, test } from "bun:test";
import { emitStack, type ManifestIR } from "./emit.ts";

const baseProviders = {
  cloudflare: {
    package: "@alchemy.run/cloudflare",
    namespace: "Cloudflare",
    providersExpr: "Cloudflare.providers()",
    stateExpr: "Cloudflare.state()",
  },
  neon: {
    package: "@alchemy.run/neon",
    namespace: "Neon",
    providersExpr: "Neon.providers()",
    stateExpr: null,
  },
};

function makeManifest(overrides: Partial<ManifestIR> = {}): ManifestIR {
  return {
    projectName: "demo",
    outputDir: "alchemy",
    entrypoint: "alchemy.run.ts",
    stateBackend: "cloudflare",
    codegenMode: "explicit",
    codegenTargets: {},
    providers: baseProviders,
    resources: {},
    outputs: {},
    ...overrides,
  };
}

describe("emitStack", () => {
  test("emits a minimal Waku app with zero Stackpanel runtime imports", () => {
    const targets = emitStack(
      makeManifest({
        resources: {
          web: {
            key: "web",
            id: "Web",
            kind: "app",
            app: "web",
            provider: "cloudflare",
            construct: "Website.Waku",
            props: {
              rootDir: "apps/web",
              name: { _alchemy: "template", parts: ["demo-web-", { _alchemy: "stage" }] },
              domain: { _alchemy: "byStage", cases: { production: "example.com" } },
              env: {
                BETTER_AUTH_SECRET: {
                  _alchemy: "redacted",
                  value: { _alchemy: "env", name: "BETTER_AUTH_SECRET", fallback: "" },
                },
              },
            },
          },
        },
        outputs: {
          webUrl: { _alchemy: "output", resource: "web", path: ["url"] },
        },
      }),
    );

    const web = targets.find((t) => t.id === "resources/web")!;
    const entry = targets.find((t) => t.id === "entrypoint")!;

    expect(web.relPath).toBe("alchemy/resources/web.ts");
    expect(web.content).toContain('import * as Cloudflare from "@alchemy.run/cloudflare";');
    expect(web.content).toContain('import * as Alchemy from "alchemy";');
    expect(web.content).toContain('import * as Effect from "effect/Effect";');
    expect(web.content).toContain('import * as Redacted from "effect/Redacted";');
    expect(web.content).not.toContain("effect/Layer");
    expect(web.content).not.toContain("@stackpanel");
    expect(web.content).toContain("const stage = yield* Alchemy.Stage;");
    expect(web.content).toContain('Cloudflare.Website.Waku("Web", {');
    expect(web.content).toContain('stage === "production" ? "example.com" : undefined');
    expect(web.content).toContain('Redacted.make(process.env.BETTER_AUTH_SECRET ?? "")');

    expect(entry.relPath).toBe("alchemy.run.ts");
    expect(entry.content).toContain("providers: Cloudflare.providers(),");
    expect(entry.content).toContain("state: Cloudflare.state(),");
    expect(entry.content).toContain('import { Web } from "./alchemy/resources/web";');
    expect(entry.content).toContain("const web = yield* Web;");
    expect(entry.content).toContain("webUrl: web.url,");
    expect(entry.content).not.toContain("Layer.mergeAll");
  });

  test("compiles fixed-point resource graph into Effect Context.Service + Layer.effect", () => {
    const targets = emitStack(
      makeManifest({
        resources: {
          web: {
            key: "web",
            id: "Web",
            kind: "app",
            app: "web",
            provider: "cloudflare",
            construct: "Website.Waku",
            props: {
              rootDir: "apps/web",
              env: {
                UPLOADS: { _alchemy: "resourceRef", resource: "uploads" },
                DATABASE_URL: {
                  _alchemy: "redacted",
                  value: { _alchemy: "output", resource: "db", path: ["connectionUri"] },
                },
              },
            },
          },
          db: {
            key: "db",
            id: "Postgres",
            kind: "component",
            provider: "neon",
            construct: "NeonProject",
            props: {
              region: "aws-us-east-1",
              pgVersion: 17,
            },
          },
          uploads: {
            key: "uploads",
            id: "Uploads",
            kind: "resource",
            provider: "cloudflare",
            construct: "R2.Bucket",
            props: {},
          },
        },
        outputs: {
          webUrl: { _alchemy: "output", resource: "web", path: ["url"] },
          dbUrl: { _alchemy: "output", resource: "db", path: ["connectionUri"] },
        },
      }),
    );

    const db = targets.find((t) => t.id === "resources/db")!;
    const uploads = targets.find((t) => t.id === "resources/uploads")!;
    const web = targets.find((t) => t.id === "resources/web")!;
    const entry = targets.find((t) => t.id === "entrypoint")!;

    expect(db.content).toContain('export class Db extends Context.Service<');
    expect(db.content).toContain("Effect.Success<typeof makeDb>");
    expect(db.content).toContain("export const DbLive = Layer.effect(Db, makeDb);");

    expect(uploads.content).toContain('export class Uploads extends Context.Service<');
    expect(uploads.content).toContain('Cloudflare.R2.Bucket("Uploads")');

    expect(web.content).toContain('import { Db } from "./db";');
    expect(web.content).toContain('import { Uploads } from "./uploads";');
    expect(web.content).toContain("const db = yield* Db;");
    expect(web.content).toContain("const uploads = yield* Uploads;");
    expect(web.content).toContain("UPLOADS: uploads,");
    expect(web.content).toContain("Output.map(db.connectionUri, (value) => Redacted.make(value))");

    expect(entry.content).toContain(
      "providers: Layer.mergeAll(Cloudflare.providers(), Neon.providers()),",
    );
    expect(entry.content).toContain("const Resources = Layer.mergeAll(DbLive, UploadsLive);");
    expect(entry.content).toContain(".pipe(Effect.provide(Resources))");
    expect(entry.content).toContain("const db = yield* Db;");
    expect(entry.content).toContain("dbUrl: db.connectionUri,");
  });

  test("chains nested service-to-service Layers in topological order", () => {
    const targets = emitStack(
      makeManifest({
        resources: {
          policy: {
            key: "policy",
            id: "Policy",
            kind: "resource",
            provider: "cloudflare",
            construct: "Worker",
            props: {
              bindings: { Bucket: { _alchemy: "resourceRef", resource: "bucket" } },
            },
          },
          bucket: {
            key: "bucket",
            id: "Bucket",
            kind: "resource",
            provider: "cloudflare",
            construct: "R2Bucket",
            props: {},
          },
        },
      }),
    );

    const entry = targets.find((t) => t.id === "entrypoint")!;
    expect(entry.content).toContain("const policyLayer = PolicyLive.pipe(Layer.provide(BucketLive));");
    expect(entry.content).toContain("const Resources = Layer.mergeAll(BucketLive, policyLayer);");
  });

  test("rejects cyclic resource dependencies", () => {
    expect(() =>
      emitStack(
        makeManifest({
          resources: {
            a: {
              key: "a",
              id: "A",
              kind: "resource",
              provider: "cloudflare",
              construct: "Worker",
              props: { b: { _alchemy: "resourceRef", resource: "b" } },
            },
            b: {
              key: "b",
              id: "B",
              kind: "resource",
              provider: "cloudflare",
              construct: "Worker",
              props: { a: { _alchemy: "resourceRef", resource: "a" } },
            },
          },
        }),
      ),
    ).toThrow(/cyclic resource dependency/);
  });

  test("honors per-target and per-resource codegen policies", () => {
    const targets = emitStack(
      makeManifest({
        codegenMode: "explicit",
        codegenTargets: { entrypoint: "once" },
        resources: {
          db: {
            key: "db",
            id: "Db",
            kind: "component",
            provider: "neon",
            construct: "NeonProject",
            codegen: "auto",
            props: {},
          },
        },
      }),
    );

    expect(targets.find((t) => t.id === "entrypoint")?.policy).toBe("once");
    expect(targets.find((t) => t.id === "resources/db")?.policy).toBe("auto");
  });
});
