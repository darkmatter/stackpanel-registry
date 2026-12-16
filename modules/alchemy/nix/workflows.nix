# Nix-packaged workflows for the standalone Alchemy v2 module:
#   - Pure Nix scaffold derivation running `ts/emit.ts` via `pkgs.bun` (zero IFD, zero network)
#   - `deployBackends.alchemy.script` (`stack deploy <app>`)
#   - `alchemy:generate` (shadcn-style selective scaffold generator: --status, --diff, --only, --overwrite)
#   - Devshell scripts (`alchemy:plan`, `alchemy:deploy`, `alchemy:dev`, `alchemy:destroy`, `alchemy:drift`)
#   - Opt-in `process-compose` service (`alchemy-dev`)
#   - Studio actions (`status`, `generate`, `plan`, `drift`, `deploy`, `destroy`)
#   - `stackpanel.doctor.alchemy` health checks
#   - `stackpanel.envs.deploy` conditional provider credentials
{
  lib,
  pkgs,
  sp,
  alchemy,
  apps,
  activeResources,
  activeProviders,
}:
let
  q = lib.escapeShellArg;
  jq = lib.getExe pkgs.jq;
  bun = lib.getExe pkgs.bun;
  diffBin = "${pkgs.diffutils}/bin/diff";
  sha256sum = "${pkgs.coreutils}/bin/sha256sum";
  alchemyLib = import ./lib.nix { inherit lib; };

  projectName = sp.name or "project";
  outputDir = lib.removeSuffix "/" (lib.removePrefix "./" alchemy.outputDir);
  entrypoint = lib.removePrefix "./" alchemy.entrypoint;

  resolvePolicy =
    targetId: resourcePolicy:
    if alchemy.codegen.targets ? ${targetId} then
      alchemy.codegen.targets.${targetId}
    else if resourcePolicy != null then
      resourcePolicy
    else
      alchemy.codegenMode;

  # Pure JSON IR consumed by `ts/emit.ts` inside `pkgs.runCommand`.
  manifest = {
    inherit
      projectName
      outputDir
      entrypoint
      ;
    inherit (alchemy) stateBackend codegenMode;
    codegenTargets = alchemy.codegen.targets;
    envLoader = {
      inherit (alchemy.envLoader) enable snippet;
    };
    providers = lib.mapAttrs (
      pid: p: {
        inherit (p)
          package
          localModule
          namespace
          providersExpr
          stateExpr
          dependsOn
          ;
        files = lib.optionalAttrs (builtins.elem pid activeProviders) (
          lib.mapAttrs (_: builtins.readFile) p.files
        );
      }
    ) alchemy.providers;
    resources = lib.mapAttrs (
      key: r: {
        inherit
          key
          ;
        inherit (r)
          id
          kind
          app
          provider
          construct
          namespace
          service
          extraImports
          codegen
          ;
        props = alchemyLib.sanitize r.props;
        customSource = if r.emit != null then builtins.readFile r.emit else null;
        extraFiles = lib.mapAttrs (_: builtins.readFile) r.extraFiles;
      }
    ) activeResources;
    outputs = alchemyLib.sanitize alchemy.outputs;
  };

  manifestFile = pkgs.writeText "alchemy-manifest.json" (builtins.toJSON manifest);

  # Pure Nix derivation: compiles the Nix fixed-point IR into standalone Alchemy v2 TS files.
  scaffoldPkg = pkgs.runCommand "alchemy-scaffold-${projectName}" { } ''
    ${bun} ${../ts/emit.ts} ${manifestFile} "$out"
  '';

  # Known targets computed purely in Nix so `files.entries` requires zero IFD.
  providerTargets = lib.concatMap (
    pid:
    lib.mapAttrsToList (
      rel: _:
      let
        normRel = lib.removePrefix "./" rel;
        id = if lib.hasPrefix "providers/" normRel then normRel else "providers/${normRel}";
      in
      {
        inherit id;
        relPath = "${outputDir}/${normRel}";
        policy = resolvePolicy id null;
      }
    ) ((alchemy.providers.${pid} or { }).files or { })
  ) activeProviders;

  resourceTargets = lib.concatLists (
    lib.mapAttrsToList (
      key: r:
      let
        id = "resources/${key}";
        extras = lib.mapAttrsToList (
          rel: _:
          let
            extraId = "resources/${key}/${rel}";
          in
          {
            id = extraId;
            relPath = "${outputDir}/resources/${rel}";
            policy = resolvePolicy extraId r.codegen;
          }
        ) r.extraFiles;
      in
      [
        {
          inherit id;
          relPath = "${outputDir}/resources/${key}.ts";
          policy = resolvePolicy id r.codegen;
        }
      ]
      ++ extras
    ) activeResources
  );

  allTargets = providerTargets ++ resourceTargets ++ [
    {
      id = "entrypoint";
      relPath = entrypoint;
      policy = resolvePolicy "entrypoint" null;
    }
  ];

  # Only targets with `auto` or `once` are handed to `stackpanel.files.entries`.
  # Targets with `explicit` remain shadcn-style on-demand via `alchemy:generate`.
  managedFileEntries = builtins.listToAttrs (
    lib.concatMap (
      t:
      if t.policy == "auto" || t.policy == "once" then
        [
          (lib.nameValuePair t.relPath {
            module = "alchemy";
            source = "alchemy";
            description = "Alchemy v2 ${t.id} (${t.policy})";
            format = "derivation";
            drv = pkgs.runCommand "alchemy-file-${lib.replaceStrings [ "/" "." ] [ "-" "-" ] t.id}" { } ''
              cp ${scaffoldPkg}/files/${q t.relPath} "$out"
            '';
            writer = "full";
            adopt = if t.policy == "once" then "refuse" else "none";
            gitignore = false;
          })
        ]
      else
        [ ]
    ) allTargets
  );

  # Evaluated runtime metadata for CLI/actions/deploy scripts (no runtime nix eval).
  runtimeConfig = pkgs.writeText "alchemy-runtime-config.json" (
    builtins.toJSON {
      inherit
        projectName
        outputDir
        entrypoint
        ;
      inherit (alchemy)
        runner
        stateBackend
        defaultProfile
        devStage
        ;
      devProfile = alchemy.dev.profile;
      devExtraArgs = alchemy.dev.extraArgs;
      stages = lib.mapAttrs (
        _: s: {
          inherit (s)
            name
            profile
            sopsEnv
            protectDestroy
            detectDrift
            adopt
            ;
        }
      ) alchemy.stages;
      apps = lib.mapAttrs (
        name: app:
        let
          a = app.deployment.alchemy;
          logicalId =
            if a.logicalId != null then
              a.logicalId
            else if activeResources ? ${name} then
              activeResources.${name}.id
            else
              null;
          include = if a.include != [ ] then a.include else lib.optional (logicalId != null) logicalId;
        in
        {
          entrypoint = if a.entrypoint != null then a.entrypoint else entrypoint;
          defaultEnv = app.deployment.defaultEnv or "prod";
          inherit (a)
            stage
            profile
            exclude
            domain
            stagingDomain
            ;
          inherit include;
        }
      ) apps;
    }
  );

  cdRoot = ''
    if [[ -n "''${STACKPANEL_ROOT:-}" ]]; then
      cd "$STACKPANEL_ROOT"
    elif [[ ! -f flake.nix ]]; then
      root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
      cd "$root"
    fi
  '';

  resolveAlchemyBin = ''
    resolve_alchemy() {
      if [[ -x ./node_modules/.bin/alchemy ]]; then
        ALCHEMY_CMD=(./node_modules/.bin/alchemy)
      elif command -v alchemy >/dev/null 2>&1; then
        ALCHEMY_CMD=(alchemy)
      elif [[ ${q alchemy.runner} == "bun" ]] && command -v bun >/dev/null 2>&1; then
        ALCHEMY_CMD=(bun alchemy)
      elif command -v npx >/dev/null 2>&1; then
        ALCHEMY_CMD=(npx alchemy)
      else
        echo "alchemy CLI not found. Install alchemy v2 in your workspace (bun add -d alchemy@latest)." >&2
        exit 1
      fi
    }
  '';

  # Helper to resolve stage/profile/flags from runtimeConfig for a given env/stage name.
  stageHelper = ''
    resolve_stage_meta() {
      local requested="$1"
      STAGE_NAME="$requested"
      STAGE_PROFILE=""
      STAGE_PROTECT="false"
      STAGE_DRIFT="false"
      STAGE_ADOPT="false"

      local match
      match=$(${jq} -rc --arg s "$requested" '
        .stages[$s] // (.stages | to_entries | map(select(.value.name == $s)) | .[0].value) // empty
      ' ${runtimeConfig})
      if [[ -n "$match" ]]; then
        STAGE_NAME=$(printf '%s' "$match" | ${jq} -r '.name')
        STAGE_PROFILE=$(printf '%s' "$match" | ${jq} -r '.profile // ""')
        STAGE_PROTECT=$(printf '%s' "$match" | ${jq} -r '.protectDestroy')
        STAGE_DRIFT=$(printf '%s' "$match" | ${jq} -r '.detectDrift')
        STAGE_ADOPT=$(printf '%s' "$match" | ${jq} -r '.adopt')
      fi
      if [[ -z "$STAGE_PROFILE" ]]; then
        STAGE_PROFILE=$(${jq} -r '.defaultProfile // ""' ${runtimeConfig})
      fi
    }
  '';

  # ---------------------------------------------------------------------------
  # 1. shadcn-style selective scaffold generator (`alchemy:generate`)
  # ---------------------------------------------------------------------------
  generateScript = pkgs.writeShellScript "alchemy-generate" ''
    set -euo pipefail
    ${cdRoot}

    MODE="write"
    ONLY=""
    OVERWRITE=false

    while [[ $# -gt 0 ]]; do
      case "$1" in
        --status)    MODE="status"; shift ;;
        --diff)      MODE="diff"; shift ;;
        --overwrite) OVERWRITE=true; shift ;;
        --only)
          if [[ $# -lt 2 ]]; then echo "Missing value for --only" >&2; exit 2; fi
          ONLY="$2"; shift 2 ;;
        --only=*)
          ONLY="''${1#--only=}"; shift ;;
        -h|--help)
          cat <<'EOF'
Usage: alchemy:generate [--status | --diff] [--only <target>] [--overwrite]

Targets:
  entrypoint            Root Alchemy stack file
  resources/<id>        Individual resource file (shorthand: <id>)
EOF
          exit 0 ;;
        *)
          echo "Unknown option: $1" >&2; exit 2 ;;
      esac
    done

    TARGETS_JSON=${scaffoldPkg}/targets.json

    matches_only() {
      local id="$1"
      local rel="$2"
      if [[ -z "$ONLY" ]]; then return 0; fi
      [[ "$id" == "$ONLY" || "$id" == "resources/$ONLY" || "$rel" == "$ONLY" ]]
    }

    if [[ "$MODE" == "status" ]]; then
      rows="[]"
      while IFS=$'\t' read -r id rel store expected policy; do
        matches_only "$id" "$rel" || continue
        state="missing"
        if [[ -f "$rel" ]]; then
          actual=$(${sha256sum} "$rel" | awk '{print $1}')
          if [[ "$actual" == "$expected" ]]; then
            state="synced"
          else
            state="customized"
          fi
        fi
        rows=$(printf '%s' "$rows" | ${jq} -c \
          --arg id "$id" --arg path "$rel" --arg policy "$policy" --arg state "$state" \
          '. + [{id: $id, path: $path, policy: $policy, state: $state}]')
      done < <(${jq} -r '.[] | [.id, .relPath, .storePath, .sha256, .policy] | @tsv' "$TARGETS_JSON")
      printf '%s\n' "$rows"
      exit 0
    fi

    matched=0
    drifted=0
    while IFS=$'\t' read -r id rel store expected policy; do
      matches_only "$id" "$rel" || continue
      matched=$((matched + 1))

      if [[ "$policy" == "off" && "$OVERWRITE" != "true" && -z "$ONLY" ]]; then
        echo "  skip    $rel (policy=off)"
        continue
      fi

      if [[ "$MODE" == "diff" ]]; then
        if [[ ! -f "$rel" ]]; then
          echo "  missing $rel ($id)"
          drifted=$((drifted + 1))
        else
          actual=$(${sha256sum} "$rel" | awk '{print $1}')
          if [[ "$actual" == "$expected" ]]; then
            echo "  synced  $rel ($id)"
          else
            drifted=$((drifted + 1))
            ${diffBin} -u --label "disk/$rel" --label "generated/$rel" "$rel" "$store" || true
          fi
        fi
        continue
      fi

      mkdir -p "$(dirname "$rel")"
      if [[ ! -f "$rel" ]]; then
        cp "$store" "$rel"
        chmod 644 "$rel"
        echo "  create  $rel ($id)"
      else
        actual=$(${sha256sum} "$rel" | awk '{print $1}')
        if [[ "$actual" == "$expected" ]]; then
          echo "  synced  $rel ($id)"
        elif [[ "$OVERWRITE" == "true" ]]; then
          cp "$store" "$rel"
          chmod 644 "$rel"
          echo "  update  $rel ($id)"
        else
          echo "  keep    $rel ($id — modified locally; pass --overwrite or --diff)"
        fi
      fi
    done < <(${jq} -r '.[] | [.id, .relPath, .storePath, .sha256, .policy] | @tsv' "$TARGETS_JSON")

    if [[ -n "$ONLY" && "$matched" -eq 0 ]]; then
      echo "No Alchemy scaffold target matched '$ONLY'." >&2
      echo "Available targets:" >&2
      ${jq} -r '.[] | "  " + .id + " (" + .relPath + ")"' "$TARGETS_JSON" >&2
      exit 2
    fi
  '';

  # ---------------------------------------------------------------------------
  # 2. Deploy backend executable (`stack deploy <app>`)
  #    Contract: <script> APP ENV [TARGET ...]
  # ---------------------------------------------------------------------------
  backendScript = pkgs.writeShellScript "alchemy-deploy-backend" ''
    set -euo pipefail
    ${cdRoot}
    ${resolveAlchemyBin}
    ${stageHelper}

    if [[ $# -lt 2 ]]; then
      echo "Usage: alchemy-deploy-backend <APP> <ENV> [TARGET ...]" >&2
      exit 2
    fi

    APP="$1"
    ENV_ARG="$2"
    shift 2

    app_json=$(${jq} -rc --arg app "$APP" '.apps[$app] // empty' ${runtimeConfig})
    if [[ -z "$app_json" ]]; then
      echo "App '$APP' is not configured for the Alchemy deploy backend." >&2
      exit 2
    fi

    EP=$(printf '%s' "$app_json" | ${jq} -r '.entrypoint')
    APP_STAGE=$(printf '%s' "$app_json" | ${jq} -r '.stage // ""')
    APP_PROFILE=$(printf '%s' "$app_json" | ${jq} -r '.profile // ""')

    resolve_stage_meta "''${APP_STAGE:-$ENV_ARG}"
    FINAL_STAGE="''${ALCHEMY_STAGE:-$STAGE_NAME}"
    FINAL_PROFILE="''${ALCHEMY_PROFILE:-''${APP_PROFILE:-$STAGE_PROFILE}}"

    if [[ ! -f "$EP" ]]; then
      echo "Missing Alchemy entrypoint '$EP'. Run \`alchemy:generate\` to scaffold it first." >&2
      exit 1
    fi

    ARGS=(deploy "$EP" --stage "$FINAL_STAGE")
    if [[ -n "$FINAL_PROFILE" ]]; then
      ARGS+=(--profile "$FINAL_PROFILE")
    fi
    while IFS= read -r inc; do
      [[ -n "$inc" ]] && ARGS+=(--include "$inc")
    done < <(printf '%s' "$app_json" | ${jq} -r '.include[]?')
    while IFS= read -r exc; do
      [[ -n "$exc" ]] && ARGS+=(--exclude "$exc")
    done < <(printf '%s' "$app_json" | ${jq} -r '.exclude[]?')

    if [[ "$STAGE_DRIFT" == "true" ]]; then
      ARGS+=(--detect-drift)
    fi
    if [[ "$STAGE_ADOPT" == "true" ]]; then
      ARGS+=(--adopt)
    fi
    if [[ -n "''${CI:-}" ]]; then
      ARGS+=(--yes --no-input)
    fi

    resolve_alchemy
    exec "''${ALCHEMY_CMD[@]}" "''${ARGS[@]}"
  '';

  # ---------------------------------------------------------------------------
  # 3. Shared runner for devshell scripts (`alchemy:plan|deploy|dev|destroy|drift`)
  # ---------------------------------------------------------------------------
  mkSubcommandScript =
    subcmd:
    pkgs.writeShellScript "alchemy-${subcmd}" ''
      set -euo pipefail
      ${cdRoot}
      ${resolveAlchemyBin}
      ${stageHelper}

      EP=$(${jq} -r '.entrypoint' ${runtimeConfig})
      STAGE_ARG=""
      FORCE_DESTROY=false
      EXTRA=()

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --) shift; EXTRA+=("$@"); break ;;
          --force-destroy) FORCE_DESTROY=true; shift ;;
          -*) EXTRA+=("$1"); shift ;;
          *)
            if [[ -z "$STAGE_ARG" ]]; then
              STAGE_ARG="$1"
            else
              EXTRA+=("$1")
            fi
            shift ;;
        esac
      done

      if [[ -z "$STAGE_ARG" ]]; then
        if [[ ${q subcmd} == "dev" ]]; then
          STAGE_ARG=$(${jq} -r '.devStage' ${runtimeConfig})
        else
          STAGE_ARG="''${ALCHEMY_STAGE:-''${STAGE:-dev}}"
        fi
      fi

      resolve_stage_meta "$STAGE_ARG"
      FINAL_STAGE="$STAGE_NAME"
      FINAL_PROFILE="''${ALCHEMY_PROFILE:-$STAGE_PROFILE}"

      if [[ ${q subcmd} == "dev" ]]; then
        DEV_PROFILE=$(${jq} -r '.devProfile // ""' ${runtimeConfig})
        if [[ -n "$DEV_PROFILE" ]]; then FINAL_PROFILE="$DEV_PROFILE"; fi
        while IFS= read -r a; do
          [[ -n "$a" ]] && EXTRA+=("$a")
        done < <(${jq} -r '.devExtraArgs[]?' ${runtimeConfig})
      fi

      if [[ ${q subcmd} == "destroy" && "$STAGE_PROTECT" == "true" && "$FORCE_DESTROY" != "true" ]]; then
        echo "Refusing to destroy protected stage '$FINAL_STAGE'. Pass --force-destroy to override." >&2
        exit 1
      fi

      if [[ ! -f "$EP" ]]; then
        echo "Missing Alchemy entrypoint '$EP'. Run \`alchemy:generate\` first." >&2
        exit 1
      fi

      ARGS=(${q subcmd} "$EP" --stage "$FINAL_STAGE")
      if [[ -n "$FINAL_PROFILE" ]]; then
        ARGS+=(--profile "$FINAL_PROFILE")
      fi
      if [[ ${q subcmd} == "deploy" && "$STAGE_DRIFT" == "true" ]]; then
        ARGS+=(--detect-drift)
      fi
      if [[ ${q subcmd} == "deploy" && "$STAGE_ADOPT" == "true" ]]; then
        ARGS+=(--adopt)
      fi

      resolve_alchemy
      exec "''${ALCHEMY_CMD[@]}" "''${ARGS[@]}" "''${EXTRA[@]}"
    '';

  # ---------------------------------------------------------------------------
  # 4. Studio Actions (strict JSON-on-stdin validated via jq, zero shell eval)
  # ---------------------------------------------------------------------------
  appNames = builtins.attrNames apps;
  stageNames = lib.unique (
    (builtins.attrNames alchemy.stages)
    ++ (lib.mapAttrsToList (_: s: s.name) alchemy.stages)
  );
  targetIds = map (t: t.id) allTargets;

  mkStudioRunAction =
    {
      name,
      subcmd,
      label,
      description,
      confirm ? null,
    }:
    {
      inherit label description confirm;
      outputMode = "stream";
      argsSchema = {
        type = "object";
        properties = {
          stage = {
            type = "string";
            description = "Target Alchemy stage.";
          } // lib.optionalAttrs (stageNames != [ ]) { enum = stageNames; };
          app = {
            type = "string";
            description = "Optional app ID to scope via `--include`.";
          } // lib.optionalAttrs (appNames != [ ]) { enum = appNames; };
        };
        additionalProperties = false;
      };
      script = toString (
        pkgs.writeShellScript "alchemy-action-${name}" ''
          set -euo pipefail
          ${cdRoot}
          ${resolveAlchemyBin}
          ${stageHelper}

          payload=$(${jq} -ers '
            if length == 1 and (.[0] | type == "object") then .[0] else error("expected JSON object") end
          ')
          req_stage=$(printf '%s' "$payload" | ${jq} -r '.stage // "dev"')
          req_app=$(printf '%s' "$payload" | ${jq} -r '.app // ""')

          if [[ -n "$req_app" ]]; then
            app_json=$(${jq} -rc --arg app "$req_app" '.apps[$app] // empty' ${runtimeConfig})
            if [[ -z "$app_json" ]]; then
              echo "Unknown Alchemy app: $req_app" >&2; exit 2
            fi
            EP=$(printf '%s' "$app_json" | ${jq} -r '.entrypoint')
          else
            app_json=""
            EP=$(${jq} -r '.entrypoint' ${runtimeConfig})
          fi

          resolve_stage_meta "$req_stage"
          if [[ ${q subcmd} == "destroy" && "$STAGE_PROTECT" == "true" ]]; then
            echo "Refusing to destroy protected stage '$STAGE_NAME' from Studio." >&2
            exit 1
          fi

          if [[ ! -f "$EP" ]]; then
            echo "Missing Alchemy entrypoint '$EP'. Run the generate action first." >&2
            exit 1
          fi

          ARGS=(${q subcmd} "$EP" --stage "$STAGE_NAME" --no-input)
          if [[ -n "$STAGE_PROFILE" ]]; then
            ARGS+=(--profile "$STAGE_PROFILE")
          fi
          if [[ ${q subcmd} == "deploy" || ${q subcmd} == "destroy" ]]; then
            ARGS+=(--yes)
          fi
          if [[ ${q subcmd} == "deploy" && "$STAGE_DRIFT" == "true" ]]; then
            ARGS+=(--detect-drift)
          fi
          if [[ -n "$app_json" ]]; then
            while IFS= read -r inc; do
              [[ -n "$inc" ]] && ARGS+=(--include "$inc")
            done < <(printf '%s' "$app_json" | ${jq} -r '.include[]?')
            while IFS= read -r exc; do
              [[ -n "$exc" ]] && ARGS+=(--exclude "$exc")
            done < <(printf '%s' "$app_json" | ${jq} -r '.exclude[]?')
          fi

          resolve_alchemy
          exec "''${ALCHEMY_CMD[@]}" "''${ARGS[@]}"
        ''
      );
    };

  studioActions = {
    status = {
      label = "Inspect Alchemy status";
      description = "Check CLI version, entrypoint presence, active profile, and scaffold sync state.";
      outputMode = "json";
      argsSchema = {
        type = "object";
        properties = {
          app = {
            type = "string";
            description = "Optional app ID filter.";
          };
        };
        additionalProperties = false;
      };
      script = toString (
        pkgs.writeShellScript "alchemy-action-status" ''
          set -euo pipefail
          ${cdRoot}
          ${resolveAlchemyBin}

          payload=$(${jq} -ers '
            if length == 1 and (.[0] | type == "object") then .[0] else error("expected JSON object") end
          ')
          req_app=$(printf '%s' "$payload" | ${jq} -r '.app // ""')

          ep=$(${jq} -r '.entrypoint' ${runtimeConfig})
          ep_exists=false
          [[ -f "$ep" ]] && ep_exists=true

          cli_version=""
          profile_info=""
          if [[ -x ./node_modules/.bin/alchemy ]]; then
            cli_version=$(./node_modules/.bin/alchemy --version 2>/dev/null | head -n1 || true)
            profile_info=$(./node_modules/.bin/alchemy profile current --no-input 2>/dev/null | head -n1 || true)
          elif command -v alchemy >/dev/null 2>&1; then
            cli_version=$(alchemy --version 2>/dev/null | head -n1 || true)
            profile_info=$(alchemy profile current --no-input 2>/dev/null | head -n1 || true)
          fi

          scaffolds=$(${generateScript} --status)

          ${jq} -cn \
            --arg entrypoint "$ep" \
            --argjson entrypointExists "$ep_exists" \
            --arg cliVersion "$cli_version" \
            --arg profile "$profile_info" \
            --arg app "$req_app" \
            --argjson scaffolds "$scaffolds" \
            '{
              entrypoint: $entrypoint,
              entrypointExists: $entrypointExists,
              cliVersion: (if $cliVersion == "" then null else $cliVersion end),
              profile: (if $profile == "" then null else $profile end),
              selectedApp: (if $app == "" then null else $app end),
              scaffolds: $scaffolds
            }'
        ''
      );
    };

    generate = {
      label = "Generate Alchemy scaffolds";
      description = "Create missing Alchemy resource/entrypoint files, preview diffs, or selectively overwrite targets.";
      outputMode = "stream";
      argsSchema = {
        type = "object";
        properties = {
          only = {
            type = "string";
            description = "Optional target ID to scope generation (e.g. `entrypoint`, `resources/web`).";
          } // lib.optionalAttrs (targetIds != [ ]) { enum = targetIds; };
          diff = {
            type = "boolean";
            description = "Show unified diff without writing files.";
          };
          overwrite = {
            type = "boolean";
            description = "Overwrite locally modified files.";
          };
        };
        additionalProperties = false;
      };
      script = toString (
        pkgs.writeShellScript "alchemy-action-generate" ''
          set -euo pipefail
          ${cdRoot}
          payload=$(${jq} -ers '
            if length == 1 and (.[0] | type == "object") then .[0] else error("expected JSON object") end
          ')
          only=$(printf '%s' "$payload" | ${jq} -r '.only // ""')
          diff_flag=$(printf '%s' "$payload" | ${jq} -r '.diff // false')
          overwrite_flag=$(printf '%s' "$payload" | ${jq} -r '.overwrite // false')

          ARGS=()
          [[ "$diff_flag" == "true" ]] && ARGS+=(--diff)
          [[ "$overwrite_flag" == "true" ]] && ARGS+=(--overwrite)
          [[ -n "$only" ]] && ARGS+=(--only "$only")
          exec ${generateScript} "''${ARGS[@]}"
        ''
      );
    };

    plan = mkStudioRunAction {
      name = "plan";
      subcmd = "plan";
      label = "Plan Alchemy stack";
      description = "Preview infrastructure changes without modifying cloud resources.";
    };

    drift = mkStudioRunAction {
      name = "drift";
      subcmd = "drift";
      label = "Detect drift";
      description = "Check live cloud resources against recorded Alchemy state.";
    };

    deploy = mkStudioRunAction {
      name = "deploy";
      subcmd = "deploy";
      label = "Deploy Alchemy stack";
      description = "Apply declared Alchemy resources to the target stage.";
      confirm = "Deploy Alchemy resources to the selected stage? This may create or modify live cloud infrastructure.";
    };

    destroy = mkStudioRunAction {
      name = "destroy";
      subcmd = "destroy";
      label = "Destroy Alchemy stage";
      description = "Tear down deployed cloud resources for a non-protected stage.";
      confirm = "Destroy deployed Alchemy resources for this stage? This cannot be undone.";
    };
  };

  # ---------------------------------------------------------------------------
  # 5. Conditional deploy-time envs from active providers + hosted state
  #    Uses `lib.mkDefault` on fields so user config or other modules (e.g.
  #    core deploy's Cloudflare host envs) can supply custom descriptions or
  #    SOPS paths without definition conflicts.
  # ---------------------------------------------------------------------------
  mkDefaultEnvVars = lib.mapAttrs (
    _: env:
    lib.mapAttrs (_: lib.mkDefault) (
      lib.filterAttrs (k: v: k != "_module" && v != null) env
    )
  );

  providerDeployEnvs = lib.mkMerge (
    map (pid: mkDefaultEnvVars ((alchemy.providers.${pid} or { }).deployEnvs or { })) activeProviders
  );

  hostedStateEnvs = lib.mkIf (alchemy.stateBackend == "hosted") (
    mkDefaultEnvVars {
      ALCHEMY_STATE_TOKEN = {
        sops = "/common/alchemy-state-token";
        required = true;
        secret = true;
        description = "Bearer token for hosted Alchemy state storage.";
      };
    }
  );

  devServiceCommand = toString (mkSubcommandScript "dev");
in
{
  inherit
    scaffoldPkg
    allTargets
    generateScript
    ;
  backend = toString backendScript;
  actions = studioActions;

  contributions = {
    files.entries = managedFileEntries // {
      ".gitignore".lines = [ ".alchemy/" ];
    };

    scripts = {
      "alchemy:generate" = {
        module = "alchemy";
        description = "Generate or diff shadcn-style Alchemy v2 scaffolds (--status, --diff, --only, --overwrite)";
        exec = ''exec ${generateScript} "$@"'';
      };
      "alchemy:plan" = {
        module = "alchemy";
        description = "Preview Alchemy v2 stack changes (`alchemy plan`)";
        exec = ''exec ${mkSubcommandScript "plan"} "$@"'';
      };
      "alchemy:deploy" = {
        module = "alchemy";
        description = "Deploy Alchemy v2 stack (`alchemy deploy`)";
        exec = ''exec ${mkSubcommandScript "deploy"} "$@"'';
      };
      "alchemy:dev" = {
        module = "alchemy";
        description = "Run Alchemy v2 local dev against live cloud resources (`alchemy dev`)";
        exec = ''exec ${devServiceCommand} "$@"'';
      };
      "alchemy:destroy" = {
        module = "alchemy";
        description = "Destroy an Alchemy v2 stage (honors stages.<env>.protectDestroy)";
        exec = ''exec ${mkSubcommandScript "destroy"} "$@"'';
      };
      "alchemy:drift" = {
        module = "alchemy";
        description = "Detect Alchemy v2 infrastructure drift (`alchemy drift`)";
        exec = ''exec ${mkSubcommandScript "drift"} "$@"'';
      };
    };

    services = lib.optionalAttrs alchemy.devEnable {
      alchemy-dev = {
        enable = true;
        module = "alchemy";
        displayName = "Alchemy Dev";
        description = "Alchemy v2 live dev loop (`alchemy dev --stage ${alchemy.devStage}`)";
        command = devServiceCommand;
        autoStart = alchemy.devAutoStart;
      };
    };

    envs.deploy = lib.mkMerge [
      providerDeployEnvs
      hostedStateEnvs
    ];

    doctor.alchemy = {
      enable = true;
      displayName = "Alchemy";
      cli = {
        description = "Alchemy v2 CLI installed in workspace";
        script = ''
          set -euo pipefail
          if [[ -x ./node_modules/.bin/alchemy ]]; then
            ver=$(./node_modules/.bin/alchemy --version)
          elif command -v alchemy >/dev/null 2>&1; then
            ver=$(alchemy --version)
          else
            echo "alchemy CLI not found; install alchemy@^2.0.0-beta in your workspace" >&2
            exit 1
          fi
          echo "alchemy $ver"
          case "$ver" in
            0.*|1.*) echo "Detected Alchemy v0/v1 ($ver); this module requires Alchemy v2." >&2; exit 1 ;;
          esac
        '';
        severity = "critical";
        timeout = 10;
      };
      entrypoint = {
        description = "Alchemy stack entrypoint exists";
        script = ''
          set -euo pipefail
          if [[ ! -f ${q entrypoint} ]]; then
            echo "Missing ${entrypoint}. Run \`alchemy:generate\` to scaffold it." >&2
            exit 1
          fi
          echo "${entrypoint} present"
        '';
        severity = "warning";
        timeout = 5;
      };
      scaffolds = {
        description = "Alchemy generated scaffold sync status";
        script = ''
          set -euo pipefail
          status=$(${generateScript} --status)
          missing=$(printf '%s' "$status" | ${jq} '[.[] | select(.state == "missing")] | length')
          customized=$(printf '%s' "$status" | ${jq} '[.[] | select(.state == "customized")] | length')
          synced=$(printf '%s' "$status" | ${jq} -r '[.[] | select(.state == "synced")] | length')
          echo "scaffolds: $synced synced, $customized customized, $missing missing"
          if [[ "$missing" -gt 0 ]]; then
            echo "Run \`alchemy:generate\` to materialize missing Alchemy files." >&2
            exit 1
          fi
        '';
        severity = "warning";
        timeout = 10;
      };
    };
  };
}
