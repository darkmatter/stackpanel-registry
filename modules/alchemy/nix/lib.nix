# Pure symbolic AST helpers for building Alchemy v2 resource graphs in Nix.
#
# Every constructor returns a small JSON-serializable attrset tagged with
# `_alchemy` so Nix fixed-point evaluation stays lazy and the generate-time
# TypeScript emitter can compile expressions directly into literal Alchemy v2 /
# Effect code (Output.map, Redacted.make, Alchemy.Stage, Context.Service).
{ lib }:
let
  resourceId =
    res:
    if builtins.isString res then
      res
    else if builtins.isAttrs res && (res._alchemy or null) == "resourceRef" then
      res.resource
    else
      throw "alchemy.lib: expected a resource reference (e.g. config.stackpanel.alchemy.resources.db) or resource ID string";

  mkOut =
    res: path:
    let
      segments =
        if builtins.isList path then
          path
        else if builtins.isString path then
          lib.splitString "." path
        else
          throw "alchemy.lib.out: expected an attribute name or path list";
    in
    {
      _alchemy = "output";
      resource = resourceId res;
      path = segments;
    };

  commonOutputNames = [
    "url"
    "connectionUri"
    "id"
    "name"
    "arn"
    "bucketName"
    "domain"
    "endpoint"
    "host"
    "port"
  ];

  # Attached as `resources.<id>.out` (internal, readOnly). Supports both
  # attribute access (`res.db.out.connectionUri`) and function call for any
  # custom attribute (`res.db.out "customAttr"` or `res.db.out [ "a" "b" ]`).
  mkResourceOut =
    id:
    lib.genAttrs commonOutputNames (attr: {
      _alchemy = "output";
      resource = id;
      path = [ attr ];
    })
    // {
      __functor = _: path: mkOut id path;
    };

  # Sanitize any arbitrary Nix value (possibly containing resource submodules)
  # into pure JSON-safe IR. Crucially, short-circuits on `_alchemy == "resourceRef"`
  # so referencing `res.uploads` in `res.web.props.bindings` never forces
  # `res.uploads.props` or triggers fixed-point recursion.
  sanitize =
    value:
    if value == null || builtins.isBool value || builtins.isInt value || builtins.isFloat value || builtins.isString value then
      value
    else if builtins.isList value then
      map sanitize value
    else if builtins.isAttrs value then
      if (value._alchemy or null) == "resourceRef" then
        {
          _alchemy = "resourceRef";
          inherit (value) resource;
        }
      else if (value._alchemy or null) == "output" then
        {
          _alchemy = "output";
          inherit (value) resource path;
        }
      else if (value._alchemy or null) == "redacted" then
        {
          _alchemy = "redacted";
          value = sanitize value.value;
        }
      else if (value._alchemy or null) == "byStage" then
        {
          _alchemy = "byStage";
          cases = lib.mapAttrs (_: sanitize) value.cases;
        }
      else if (value._alchemy or null) == "env" then
        {
          _alchemy = "env";
          inherit (value) name;
          fallback = if (value.fallback or null) == null then null else sanitize value.fallback;
        }
      else if (value._alchemy or null) == "raw" then
        {
          _alchemy = "raw";
          inherit (value) code;
        }
      else if (value._alchemy or null) == "stage" then
        { _alchemy = "stage"; }
      else if (value._alchemy or null) == "template" then
        {
          _alchemy = "template";
          parts = map sanitize value.parts;
        }
      else
        lib.mapAttrs (_: sanitize) value
    else
      throw "alchemy.lib.sanitize: unsupported value of type ${builtins.typeOf value}";
in
{
  inherit mkResourceOut sanitize;

  # Reference another declared resource (for Worker bindings / Effect Layer deps).
  ref = res: {
    _alchemy = "resourceRef";
    resource = resourceId res;
  };

  # Reference a symbolic Output attribute on another resource.
  out = mkOut;

  # Wrap a literal, env read, or Output in Redacted.make (or Output.map(..., Redacted.make)).
  redacted = value: {
    _alchemy = "redacted";
    inherit value;
  };

  # Read an environment variable at deploy time (process.env.<NAME> ?? <fallback>).
  env = name: {
    _alchemy = "env";
    inherit name;
    fallback = null;
  };

  envDefault = name: fallback: {
    _alchemy = "env";
    inherit name fallback;
  };

  # Branch a property value on `yield* Alchemy.Stage`.
  # Use `default` for the fallback branch (emits `undefined` when omitted or null).
  byStage = cases: {
    _alchemy = "byStage";
    inherit cases;
  };

  # Current Alchemy stage (`yield* Alchemy.Stage`).
  stage = {
    _alchemy = "stage";
  };

  # Interpolate literal strings and expressions (e.g. `a.template [ "app-" a.stage ]`).
  template = parts: {
    _alchemy = "template";
    inherit parts;
  };

  # Explicit TypeScript expression escape hatch.
  raw = code: {
    _alchemy = "raw";
    inherit code;
  };
}
