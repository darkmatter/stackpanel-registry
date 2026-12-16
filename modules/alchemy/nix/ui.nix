# Pure Nix Studio panels (json-render `spec.widgets` + `mkPanelFromSpFields`).
# Zero custom iframe JavaScript required.
{
  lib,
  sp,
  alchemy,
  apps,
  activeResources,
  activeProviders,
  appFields,
}:
let
  ui = lib.stackpanel.ui;
  appIds = builtins.attrNames apps;
  hasApps = appIds != [ ];
  firstApp = if hasApps then builtins.head appIds else "";

  resourceRows = lib.mapAttrsToList (
    key: r:
    let
      targetId = "resources/${key}";
      policy =
        if alchemy.codegen.targets ? ${targetId} then
          alchemy.codegen.targets.${targetId}
        else if r.codegen != null then
          r.codegen
        else
          alchemy.codegenMode;
    in
    {
      name = key;
      kind = r.kind;
      provider = r.provider;
      construct = r.construct;
      logicalId = r.id;
      codegen = policy;
    }
  ) activeResources;

  stageRows = lib.mapAttrsToList (key: s: {
    env = key;
    stage = s.name;
    profile = if s.profile != null then s.profile else "(default)";
    protectDestroy = s.protectDestroy;
  }) alchemy.stages;

  liveChildren = lib.optional hasApps "appTarget" ++ [ "liveStatus" ];

  sidebarWidgets = {
    root.stack = {
      direction = "vertical";
      children = [
        "summary"
        "resourcesSection"
        "stagesSection"
        "liveSection"
        "actionsSection"
      ];
    };

    summary.stack = {
      direction = "horizontal";
      children = [
        "entrypointMetric"
        "resourcesMetric"
        "providersMetric"
        "codegenMetric"
      ];
    };
    entrypointMetric.metric = {
      label = "Entrypoint";
      value = alchemy.entrypoint;
    };
    resourcesMetric.metric = {
      label = "Resources";
      value = builtins.length resourceRows;
    };
    providersMetric.metric = {
      label = "Providers";
      value =
        if activeProviders == [ ] then "none" else lib.concatStringsSep ", " activeProviders;
    };
    codegenMetric.metric = {
      label = "Codegen Mode";
      value = alchemy.codegenMode;
    };

    resourcesSection.section = {
      title = "Resource Graph";
      children = [ "resourcesTable" ];
    };
    resourcesTable.table = {
      columns = [
        { key = "name"; label = "Resource"; }
        { key = "kind"; label = "Kind"; }
        { key = "provider"; label = "Provider"; }
        { key = "construct"; label = "Construct"; }
        { key = "logicalId"; label = "Logical ID"; }
        { key = "codegen"; label = "Codegen"; }
      ];
      rows = resourceRows;
    };

    stagesSection.section = {
      title = "Stages";
      children = [ "stagesTable" ];
    };
    stagesTable.table = {
      columns = [
        { key = "env"; label = "Env"; }
        { key = "stage"; label = "Alchemy Stage"; }
        { key = "profile"; label = "Profile"; }
        { key = "protectDestroy"; label = "Protected"; }
      ];
      rows = stageRows;
    };

    liveSection.section = {
      title = "Live Status & Scaffold Sync";
      children = liveChildren;
    };
    liveStatus.statusView =
      {
        action = "status";
      }
      // lib.optionalAttrs hasApps {
        app = ui.read "/local/app";
      };

    actionsSection.section = {
      title = "Actions";
      children = [ "moduleActions" ];
    };
    moduleActions.actions.ids = [
      "generate"
      "plan"
      "drift"
      "deploy"
      "destroy"
    ];
  }
  // lib.optionalAttrs hasApps {
    appTarget.appPicker = {
      label = "App";
      apps = ui.read "/data/appIds";
      value = ui.bindLocal "app";
    };
  };
in
{
  alchemy-sidebar = {
    module = "alchemy";
    title = "Alchemy";
    description = "Alchemy v2 resource graph, scaffold sync, and deployments";
    icon = "flask-conical";
    slot = "sidebar";
    nav = {
      section = "Cloud";
      label = "Alchemy";
    };
    spec = {
      state =
        lib.optionalAttrs hasApps {
          data.appIds = appIds;
          local.app = firstApp;
        };
      widgets = sidebarWidgets;
    };
  };

  alchemy-app-config =
    (lib.stackpanel.panels.mkPanelFromSpFields {
      module = "alchemy";
      title = "Alchemy configuration";
      icon = "flask-conical";
      fields = appFields;
      optionPrefix = "deployment.alchemy";
      inherit apps;
      order = 20;
    })
    // {
      slot = "app:deployment";
    };
}
