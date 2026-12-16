import * as Neon from "@alchemy.run/neon";
import * as Context from "effect/Context";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";

const makeDb = Effect.gen(function* () {
  return yield* Neon.NeonProject("Postgres", {
    pgVersion: 17,
    region: "aws-us-east-1",
  });
});

export class Db extends Context.Service<
  Db,
  Effect.Success<typeof makeDb>
>()("Db") {}

export const DbLive = Layer.effect(Db, makeDb);
