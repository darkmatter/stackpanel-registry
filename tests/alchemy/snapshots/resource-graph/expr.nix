{
  lib,
  sp,
  state,
}:
let
  inherit (sp.alchemy.lib) sanitize;
  panels = lib.listToAttrs (
    map (p: lib.nameValuePair p.id { inherit (p) module slot title; }) (
      builtins.filter (p: p.module == "alchemy") state.panelsList
    )
  );
in
{
  inherit panels;
  providers = builtins.sort builtins.lessThan (builtins.attrNames sp.alchemy.providers);
  adapters = builtins.sort builtins.lessThan (builtins.attrNames sp.alchemy.adapters);
  resources = lib.mapAttrs (
    _: r: {
      inherit (r)
        enable
        kind
        app
        provider
        construct
        id
        codegen
        ;
      props = sanitize r.props;
    }
  ) sp.alchemy.resources;
  outputs = sanitize sp.alchemy.outputs;
  deployEnvs = builtins.sort builtins.lessThan (builtins.attrNames sp.envs.deploy);
  scripts = builtins.sort builtins.lessThan (
    builtins.filter (n: lib.hasPrefix "alchemy:" n) (builtins.attrNames sp.scripts)
  );
  services = builtins.sort builtins.lessThan (builtins.attrNames sp.services);
}
