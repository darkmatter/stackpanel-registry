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
  bun = lib.getExe pkgs.bun;
  diffBin = "${pkgs.diffutils}/bin/diff";
  genScript = sp.modules.alchemy.actions.generate.script;
  statusScript = sp.modules.alchemy.actions.status.script;
  panelsById = lib.listToAttrs (map (p: lib.nameValuePair p.id p) state.panelsList);

  # 1. Pure Nix unit tests (nixtest)
  nixtestLib = import "${inputs.stackpanel.inputs.nixtest.outPath}/src";
  unitResults = nixtestLib.assertTests (
    nixtestLib.runTests (
      import ./unit.nix {
        inherit lib pkgs inputs;
        stackpanelOptions = legacyPackages.stackpanelOptions;
      }
    )
  );

  # 2. Pure Nix namaka golden snapshot check (`snapshots/_snapshots/resource-graph`)
  namakaSnapshots = inputs.self.snapshots;

  # 3. SDK module contract validation (enabled = false and enabled = true)
  validated = inputs.stackpanel.lib.validateModule {
    inherit pkgs;
    module = inputs.alchemy.stackpanelModules.default;
    moduleId = "alchemy";
    inputs = inputs.stackpanel.inputs // {
      alchemy = inputs.alchemy;
    };
  };
in
assert builtins.seq unitResults true;
assert builtins.deepSeq namakaSnapshots true;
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
      pkgs.diffutils
      pkgs.bun
    ];
  }
  ''
    set -euo pipefail

    echo "=== 1. nixtest unit tests ==="
    printf '%s' ${lib.escapeShellArg unitResults}

    echo "=== 2. TS emitter unit tests (bun test) ==="
    ${bun} test ${inputs.alchemy.outPath}/ts/emit.test.ts

    echo "=== 3. End-to-end scaffold generation & golden TS snapshot diff ==="
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    export STACKPANEL_ROOT="$work"

    # Initial status reports all 4 targets missing
    status0=$(printf '{}' | ${statusScript})
    test "$(printf '%s' "$status0" | ${jq} -r '[.scaffolds[] | select(.state == "missing")] | length')" = "4"

    # Generate all missing targets and diff against committed golden snapshots
    printf '{}' | ${genScript}
    ${diffBin} -ru ${./golden} "$work"

    # Ensure zero Stackpanel runtime imports in emitted files
    ! grep -q '@stackpanel' "$work/alchemy.run.ts" "$work/alchemy/resources/"*.ts

    # Status now reports all 4 synced
    status1=$(printf '{}' | ${statusScript})
    test "$(printf '%s' "$status1" | ${jq} -r '[.scaffolds[] | select(.state == "synced")] | length')" = "4"

    # Customize two files; default generate preserves both, selective --only --overwrite restores only web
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
