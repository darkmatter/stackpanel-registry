import * as Cloudflare from "@alchemy.run/cloudflare";
import * as Context from "effect/Context";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";

const makeUploads = Effect.gen(function* () {
  return yield* Cloudflare.R2.Bucket("Uploads");
});

export class Uploads extends Context.Service<
  Uploads,
  Effect.Success<typeof makeUploads>
>()("Uploads") {}

export const UploadsLive = Layer.effect(Uploads, makeUploads);
