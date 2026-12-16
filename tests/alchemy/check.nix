{
  lib,
  pkgs,
  inputs,
  legacyPackages,
}:
let
  sp = legacyPackages.stackpanelFullConfig;
  state = legacyPackages.stackpanelSerializable;
  jq = lib.getExe pkgs.jq;
  genScript = sp.modules.alchemy.actions.generate.script;
  statusScript = sp.modules.alchemy.actions.status.script;
  panelsById = lib.listToAttrs (map (p: lib.nameValuePair p.id p) state.panelsList);
  validated = inputs.stackpanel.lib.validateModule {
    inherit pkgs;
    module = inputs.alchemy.stackpanelModules.default;
    moduleId = "alchemy";
    inputs = inputs.stackpanel.inputs // {
      alchemy = inputs.alchemy;
    };
  };
in
assert validated;
assert sp.modules.alchemy.enable;
assert sp.deployBackends.alchemy.script != null;
assert sp.services ? alchemy-dev && sp.services.alchemy-dev.autoStart == false;
assert sp.envs.deploy ? CLOUDFLARE_API_TOKEN && sp.envs.deploy ? CLOUDFLARE_ACCOUNT_ID;
assert sp.envs.deploy ? NEON_API_KEY;
assert sp.files.entries ? "alchemy/resources/db.ts";
assert !(sp.files.entries ? "alchemy/resources/web.ts");
assert !(sp.files.entries ? "alchemy.run.ts");
assert panelsById ? alchemy-sidebar && panelsById.alchemy-sidebar.slot == "sidebar";
assert panelsById ? alchemy-app-config && panelsById.alchemy-app-config.slot == "app:deployment";
pkgs.runCommand "alchemy-module-acceptance"
  {
    nativeBuildInputs = [
      pkgs.jq
      pkgs.gnugrep
    ];
  }
  ''
    set -euo pipefail
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    export STACKPANEL_ROOT="$work"

    # 1. Initial status reports all 4 targets missing
    status0=$(printf '{}' | ${statusScript})
    test "$(printf '%s' "$status0" | ${jq} -r '[.scaffolds[] | select(.state == "missing")] | length')" = "4"

    # 2. Generate all missing targets
    printf '{}' | ${genScript}
    test -f "$work/alchemy.run.ts"
    test -f "$work/alchemy/resources/db.ts"
    test -f "$work/alchemy/resources/uploads.ts"
    test -f "$work/alchemy/resources/web.ts"

    # 3. Verify emitted Effect Service/Layer + Alchemy v2 code (zero @stackpanel imports!)
    grep -q 'Cloudflare.Website.Waku("Web"' "$work/alchemy/resources/web.ts"
    grep -q 'const db = yield\* Db;' "$work/alchemy/resources/web.ts"
    grep -q 'const uploads = yield\* Uploads;' "$work/alchemy/resources/web.ts"
    grep -q 'Output.map(db.connectionUri, (value) => Redacted.make(value))' "$work/alchemy/resources/web.ts"
    grep -q 'export class Db extends Context.Service<' "$work/alchemy/resources/db.ts"
    grep -q 'export const DbLive = Layer.effect(Db, makeDb);' "$work/alchemy/resources/db.ts"
    grep -q 'Layer.mergeAll(Cloudflare.providers(), Neon.providers())' "$work/alchemy.run.ts"
    grep -q 'Layer.mergeAll(DbLive, UploadsLive)' "$work/alchemy.run.ts"
    grep -q '.pipe(Effect.provide(Resources))' "$work/alchemy.run.ts"
    ! grep -q '@stackpanel' "$work/alchemy.run.ts" "$work/alchemy/resources/"*.ts

    # 4. Status now reports all 4 synced
    status1=$(printf '{}' | ${statusScript})
    test "$(printf '%s' "$status1" | ${jq} -r '[.scaffolds[] | select(.state == "synced")] | length')" = "4"

    # 5. Customize two files; default generate preserves both, selective --only --overwrite restores only web
    printf '\n// user edit\n' >> "$work/alchemy.run.ts"
    printf '\n// user edit\n' >> "$work/alchemy/resources/web.ts"

    printf '{}' | ${genScript}
    grep -q '// user edit' "$work/alchemy.run.ts"
    grep -q '// user edit' "$work/alchemy/resources/web.ts"

    printf '{"only":"resources/web","overwrite":true}' | ${genScript}
    grep -q '// user edit' "$work/alchemy.run.ts"
    ! grep -q '// user edit' "$work/alchemy/resources/web.ts"

    touch "$out"
  ''
