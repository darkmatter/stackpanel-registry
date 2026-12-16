import * as Cloudflare from "@alchemy.run/cloudflare";
import * as Alchemy from "alchemy";
import * as Output from "alchemy/Output";
import * as Effect from "effect/Effect";
import * as Redacted from "effect/Redacted";
import { Db } from "./db";
import { Uploads } from "./uploads";

export const Web = Effect.gen(function* () {
  const stage = yield* Alchemy.Stage;
  const db = yield* Db;
  const uploads = yield* Uploads;
  return yield* Cloudflare.Website.Waku("Web", {
    compatibility: {
      date: "2026-05-12",
      flags: ["nodejs_compat"],
    },
    domain: stage === "production" ? "example.com" : stage === "staging" ? "staging.example.com" : undefined,
    env: {
      BETTER_AUTH_SECRET: Redacted.make(process.env.BETTER_AUTH_SECRET ?? ""),
      DATABASE_URL: Output.map(db.connectionUri, (value) => Redacted.make(value)),
      PUBLIC_URL: process.env.PUBLIC_URL ?? "https://example.com",
      UPLOADS: uploads,
    },
    name: `alchemy-demo-web-${stage}`,
    rootDir: "apps/web",
  });
});
