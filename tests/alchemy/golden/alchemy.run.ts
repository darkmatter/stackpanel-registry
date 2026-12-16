import * as Cloudflare from "@alchemy.run/cloudflare";
import * as Neon from "@alchemy.run/neon";
import * as Alchemy from "alchemy";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import { Db, DbLive } from "./alchemy/resources/db";
import { UploadsLive } from "./alchemy/resources/uploads";
import { Web } from "./alchemy/resources/web";

const Resources = Layer.mergeAll(DbLive, UploadsLive);

export default Alchemy.Stack(
  "alchemy-demo",
  {
    providers: Layer.mergeAll(Cloudflare.providers(), Neon.providers()),
    state: Cloudflare.state(),
  },
  Effect.gen(function* () {
    const db = yield* Db;
    const web = yield* Web;
    return {
      dbUrl: db.connectionUri,
      webUrl: web.url,
    };
  }).pipe(Effect.provide(Resources)),
);
