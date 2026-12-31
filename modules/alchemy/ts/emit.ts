#!/usr/bin/env bun
/**
 * Pure, zero-dependency Alchemy v2 + Effect TypeScript emitter.
 *
 * Reads the Nix-evaluated IR manifest (`manifest.json`) and writes:
 *   - `<outDir>/files/<outputDir>/resources/<id>.ts` (Effect Context.Service + Layer.effect or Effect.gen)
 *   - `<outDir>/files/<entrypoint>`                  (Alchemy.Stack composing Layer graph + apps + outputs)
 *   - `<outDir>/targets.json`                        (target ID -> relPath, storePath, sha256, policy)
 *
 * Every emitted file is standalone, idiomatic Alchemy v2 + Effect v4 TypeScript
 * with zero Stackpanel runtime imports, so ejecting means deleting `.stack/` and `flake.nix`.
 */

import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, posix, resolve } from "node:path";

export type CodegenPolicy = "explicit" | "auto" | "once" | "off";

export interface ImportSpec {
  readonly from: string;
  readonly namespace?: string | null;
  readonly named?: readonly string[];
  readonly default?: string | null;
}

export interface ProviderSpec {
  readonly package?: string | null;
  readonly localModule?: string | null;
  readonly namespace: string;
  readonly providersExpr: string;
  readonly stateExpr?: string | null;
  readonly dependsOn?: readonly string[];
  readonly files?: Record<string, string>;
}

export interface ResourceIR {
  readonly key: string;
  readonly id: string;
  readonly kind: "resource" | "app" | "component";
  readonly app?: string | null;
  readonly provider: string;
  readonly construct: string;
  readonly namespace?: string | null;
  readonly service?: boolean | null;
  readonly props: Record<string, unknown>;
  readonly extraImports?: readonly ImportSpec[];
  readonly codegen?: CodegenPolicy | null;
  readonly customSource?: string | null;
  readonly extraFiles?: Record<string, string>;
}

export interface ManifestIR {
  readonly projectName: string;
  readonly outputDir: string;
  readonly entrypoint: string;
  readonly stateBackend: "configured" | "cloudflare" | "local" | "aws" | "hosted";
  readonly codegenMode: CodegenPolicy;
  readonly codegenTargets: Record<string, CodegenPolicy>;
  readonly envLoader?: {
    readonly enable: boolean;
    readonly snippet: string;
  };
  readonly providers: Record<string, ProviderSpec>;
  readonly resources: Record<string, ResourceIR>;
  readonly outputs: Record<string, unknown>;
}

export interface EmittedTarget {
  readonly id: string;
  readonly relPath: string;
  readonly content: string;
  readonly sha256: string;
  readonly policy: CodegenPolicy;
}

interface ExprUsage {
  readonly deps: Set<string>;
  usesStage: boolean;
  usesOutput: boolean;
  usesRedacted: boolean;
}

function createUsage(): ExprUsage {
  return {
    deps: new Set(),
    usesStage: false,
    usesOutput: false,
    usesRedacted: false,
  };
}

export function toPascalCase(input: string): string {
  const parts = input.split(/[^A-Za-z0-9]+/).filter(Boolean);
  const joined = parts.map((p) => p.charAt(0).toUpperCase() + p.slice(1)).join("");
  return /^[0-9]/.test(joined) ? `R${joined}` : joined || "Resource";
}

export function toCamelCase(input: string): string {
  const pascal = toPascalCase(input);
  return pascal.charAt(0).toLowerCase() + pascal.slice(1);
}

function isIdent(key: string): boolean {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(key);
}

function formatKey(key: string): string {
  return isIdent(key) ? key : JSON.stringify(key);
}

function formatPropAccess(base: string, segments: readonly string[]): string {
  let out = base;
  for (const seg of segments) {
    out += isIdent(seg) ? `.${seg}` : `[${JSON.stringify(seg)}]`;
  }
  return out;
}

function isTagged(value: unknown): value is Record<string, unknown> & { _alchemy: string } {
  return (
    typeof value === "object" &&
    value !== null &&
    !Array.isArray(value) &&
    typeof (value as Record<string, unknown>)._alchemy === "string"
  );
}

function isOutputExpr(value: unknown): boolean {
  if (!isTagged(value)) return false;
  if (value._alchemy === "output") return true;
  if (value._alchemy === "redacted") return isOutputExpr(value.value);
  return false;
}

function renderExpr(value: unknown, usage: ExprUsage, indent: number): string {
  if (value === null || value === undefined) return "undefined";
  if (typeof value === "boolean" || typeof value === "number") return String(value);
  if (typeof value === "string") return JSON.stringify(value);

  if (Array.isArray(value)) {
    if (value.length === 0) return "[]";
    const rendered = value.map((item) => renderExpr(item, usage, indent + 2));
    if (rendered.every((r) => !r.includes("\n")) && rendered.join(", ").length < 60) {
      return `[${rendered.join(", ")}]`;
    }
    const pad = " ".repeat(indent + 2);
    const closePad = " ".repeat(indent);
    return `[\n${rendered.map((r) => `${pad}${r},`).join("\n")}\n${closePad}]`;
  }

  if (isTagged(value)) {
    switch (value._alchemy) {
      case "resourceRef": {
        const resKey = String(value.resource);
        usage.deps.add(resKey);
        return toCamelCase(resKey);
      }
      case "output": {
        const resKey = String(value.resource);
        const path = Array.isArray(value.path) ? value.path.map(String) : [];
        usage.deps.add(resKey);
        return formatPropAccess(toCamelCase(resKey), path);
      }
      case "redacted": {
        usage.usesRedacted = true;
        const inner = value.value;
        if (isOutputExpr(inner)) {
          usage.usesOutput = true;
          const innerCode = renderExpr(inner, usage, indent);
          return `Output.map(${innerCode}, (value) => Redacted.make(value))`;
        }
        const innerCode = renderExpr(inner, usage, indent);
        return `Redacted.make(${innerCode})`;
      }
      case "env": {
        const name = String(value.name);
        const access = isIdent(name) ? `process.env.${name}` : `process.env[${JSON.stringify(name)}]`;
        if (value.fallback === null || value.fallback === undefined) {
          return `${access} ?? ""`;
        }
        return `${access} ?? ${renderExpr(value.fallback, usage, indent)}`;
      }
      case "stage": {
        usage.usesStage = true;
        return "stage";
      }
      case "template": {
        const parts = Array.isArray(value.parts) ? value.parts : [];
        const chunks = parts.map((part) => {
          if (typeof part === "string") {
            return part.replaceAll("\\", "\\\\").replaceAll("`", "\\`").replaceAll("${", "\\${");
          }
          return `\${${renderExpr(part, usage, indent)}}`;
        });
        return `\`${chunks.join("")}\``;
      }
      case "byStage": {
        usage.usesStage = true;
        const cases = (value.cases ?? {}) as Record<string, unknown>;
        const entries = Object.entries(cases).filter(([k]) => k !== "default");
        const fallback = "default" in cases ? renderExpr(cases.default, usage, indent) : "undefined";
        if (entries.length === 0) return fallback;
        return entries.reduceRight(
          (acc, [stageName, expr]) =>
            `stage === ${JSON.stringify(stageName)} ? ${renderExpr(expr, usage, indent)} : ${acc}`,
          fallback,
        );
      }
      case "raw": {
        const code = typeof value.code === "string" ? value.code : "undefined";
        if (/\bstage\b/.test(code)) usage.usesStage = true;
        if (/\bOutput\./.test(code)) usage.usesOutput = true;
        if (/\bRedacted\./.test(code)) usage.usesRedacted = true;
        return code;
      }
      default:
        throw new Error(`alchemy emit: unknown _alchemy tag "${value._alchemy}"`);
    }
  }

  if (typeof value === "object") {
    const entries = Object.entries(value as Record<string, unknown>).filter(([, v]) => v !== undefined);
    if (entries.length === 0) return "{}";
    const pad = " ".repeat(indent + 2);
    const closePad = " ".repeat(indent);
    const lines = entries.map(
      ([k, v]) => `${pad}${formatKey(k)}: ${renderExpr(v, usage, indent + 2)},`,
    );
    return `{\n${lines.join("\n")}\n${closePad}}`;
  }

  throw new Error(`alchemy emit: unsupported value type "${typeof value}"`);
}

function collectImports(specs: readonly ImportSpec[]): string {
  const byModule = new Map<
    string,
    { namespace: string | null; defaultName: string | null; named: Set<string> }
  >();

  for (const spec of specs) {
    let entry = byModule.get(spec.from);
    if (!entry) {
      entry = { namespace: null, defaultName: null, named: new Set() };
      byModule.set(spec.from, entry);
    }
    if (spec.namespace) {
      if (entry.namespace && entry.namespace !== spec.namespace) {
        throw new Error(
          `alchemy emit: conflicting namespace imports for "${spec.from}": "${entry.namespace}" vs "${spec.namespace}"`,
        );
      }
      entry.namespace = spec.namespace;
    }
    if (spec.default) {
      entry.defaultName = spec.default;
    }
    for (const n of spec.named ?? []) {
      entry.named.add(n);
    }
  }

  const lines: string[] = [];
  const sortedModules = [...byModule.keys()].sort((a, b) => {
    const aRel = a.startsWith(".") ? 1 : 0;
    const bRel = b.startsWith(".") ? 1 : 0;
    if (aRel !== bRel) return aRel - bRel;
    return a.localeCompare(b);
  });

  for (const from of sortedModules) {
    const entry = byModule.get(from)!;
    if (entry.namespace) {
      lines.push(`import * as ${entry.namespace} from ${JSON.stringify(from)};`);
    }
    const namedList = [...entry.named].sort();
    if (entry.defaultName && namedList.length > 0) {
      lines.push(
        `import ${entry.defaultName}, { ${namedList.join(", ")} } from ${JSON.stringify(from)};`,
      );
    } else if (entry.defaultName) {
      lines.push(`import ${entry.defaultName} from ${JSON.stringify(from)};`);
    } else if (namedList.length > 0) {
      lines.push(`import { ${namedList.join(", ")} } from ${JSON.stringify(from)};`);
    }
  }
  return lines.join("\n");
}

function topoSort(nodes: readonly string[], edges: Map<string, Set<string>>): string[] {
  const visited = new Set<string>();
  const visiting = new Set<string>();
  const order: string[] = [];
  const stack: string[] = [];

  function visit(node: string) {
    if (visited.has(node)) return;
    if (visiting.has(node)) {
      const cycleStart = stack.indexOf(node);
      const cycle = [...stack.slice(cycleStart), node].join(" -> ");
      throw new Error(`alchemy emit: cyclic resource dependency detected: ${cycle}`);
    }
    visiting.add(node);
    stack.push(node);
    const deps = [...(edges.get(node) ?? [])].sort();
    for (const dep of deps) {
      visit(dep);
    }
    stack.pop();
    visiting.delete(node);
    visited.add(node);
    order.push(node);
  }

  for (const node of [...nodes].sort()) {
    visit(node);
  }
  return order;
}

function normalizePosix(p: string): string {
  return p.replaceAll("\\", "/").replace(/^\.\//, "").replace(/\/+$/, "");
}

function relativeImport(fromFile: string, toFile: string): string {
  const rel = posix.relative(posix.dirname(fromFile), toFile).replace(/\.ts$/, "");
  return rel.startsWith(".") ? rel : `./${rel}`;
}

function providerImportFrom(
  providerId: string,
  provider: ProviderSpec,
  fromFile: string,
  outputDir: string,
): string {
  if (provider.package) {
    return provider.package;
  }
  if (provider.localModule) {
    return relativeImport(fromFile, `${outputDir}/${normalizePosix(provider.localModule)}`);
  }
  throw new Error(
    `alchemy emit: provider "${providerId}" must specify either "package" or "localModule"`,
  );
}

function expandActiveProviders(
  seeds: readonly string[],
  providers: Record<string, ProviderSpec>,
): string[] {
  const visited = new Set<string>();
  const visiting = new Set<string>();
  const stack: string[] = [];

  function visit(pid: string) {
    if (visited.has(pid)) return;
    if (visiting.has(pid)) {
      const cycleStart = stack.indexOf(pid);
      const cycle = [...stack.slice(cycleStart), pid].join(" -> ");
      throw new Error(`alchemy emit: cyclic provider dependency detected: ${cycle}`);
    }
    const spec = providers[pid];
    if (!spec) {
      throw new Error(`alchemy emit: unknown active provider "${pid}"`);
    }
    visiting.add(pid);
    stack.push(pid);
    for (const dep of spec.dependsOn ?? []) {
      visit(dep);
    }
    stack.pop();
    visiting.delete(pid);
    visited.add(pid);
  }

  for (const seed of seeds) {
    visit(seed);
  }
  return [...visited].sort();
}

function renderProvidersLayer(
  activeProviders: readonly string[],
  providers: Record<string, ProviderSpec>,
): string {
  const activeSet = new Set(activeProviders);
  const depsOf = new Map<string, string[]>();
  const dependedOn = new Set<string>();
  let hasDeps = false;

  for (const pid of activeProviders) {
    const deps = (providers[pid]!.dependsOn ?? []).filter((d) => activeSet.has(d));
    depsOf.set(pid, deps);
    if (deps.length > 0) {
      hasDeps = true;
      for (const d of deps) dependedOn.add(d);
    }
  }

  const mergeExprs = (exprs: readonly string[]): string =>
    exprs.length === 1 ? exprs[0]! : `Layer.mergeAll(${exprs.join(", ")})`;

  if (!hasDeps) {
    return mergeExprs(activeProviders.map((pid) => providers[pid]!.providersExpr));
  }

  const memo = new Map<string, number>();
  const depth = (pid: string): number => {
    const cached = memo.get(pid);
    if (cached !== undefined) return cached;
    const deps = depsOf.get(pid) ?? [];
    const d = deps.length === 0 ? 0 : 1 + Math.max(...deps.map(depth));
    memo.set(pid, d);
    return d;
  };

  for (const pid of activeProviders) depth(pid);
  const maxDepth = Math.max(1, ...activeProviders.map((pid) => memo.get(pid) ?? 0));

  const levels = new Map<number, string[]>();
  for (const pid of activeProviders) {
    const deps = depsOf.get(pid) ?? [];
    const lvl = deps.length === 0 && !dependedOn.has(pid) ? maxDepth : (memo.get(pid) ?? 0);
    const list = levels.get(lvl) ?? [];
    list.push(providers[pid]!.providersExpr);
    levels.set(lvl, list);
  }

  const sortedLevels = [...levels.keys()].sort((a, b) => a - b);
  let acc = mergeExprs(levels.get(sortedLevels[0]!)!);
  for (const lvl of sortedLevels.slice(1)) {
    acc = `${mergeExprs(levels.get(lvl)!)}.pipe(Layer.provideMerge(${acc}))`;
  }
  return acc;
}

function resolvePolicy(
  targetId: string,
  resourcePolicy: CodegenPolicy | null | undefined,
  manifest: ManifestIR,
): CodegenPolicy {
  if (manifest.codegenTargets && targetId in manifest.codegenTargets) {
    return manifest.codegenTargets[targetId]!;
  }
  if (resourcePolicy) {
    return resourcePolicy;
  }
  return manifest.codegenMode;
}

function sha256(content: string): string {
  return createHash("sha256").update(content).digest("hex");
}

export function emitStack(manifest: ManifestIR): EmittedTarget[] {
  const outputDir = normalizePosix(manifest.outputDir || "alchemy");
  const entrypoint = normalizePosix(manifest.entrypoint || "alchemy.run.ts");
  const resourceKeys = Object.keys(manifest.resources).sort();

  // Pass 1: analyze every resource expression + collect dependency graph.
  const usages = new Map<string, ExprUsage>();
  const propsCodes = new Map<string, string>();
  const edges = new Map<string, Set<string>>();
  const referencedBy = new Map<string, Set<string>>();

  for (const key of resourceKeys) {
    referencedBy.set(key, new Set());
  }

  for (const key of resourceKeys) {
    const res = manifest.resources[key]!;
    const usage = createUsage();
    const hasProps = Object.keys(res.props ?? {}).length > 0;
    const propsCode = hasProps ? renderExpr(res.props, usage, 2) : "";
    for (const dep of usage.deps) {
      if (!(dep in manifest.resources)) {
        throw new Error(
          `alchemy emit: resource "${key}" references unknown or disabled resource "${dep}"`,
        );
      }
      referencedBy.get(dep)!.add(key);
    }
    usages.set(key, usage);
    propsCodes.set(key, propsCode);
    edges.set(key, usage.deps);
  }

  // Analyze outputs references as well.
  const outputUsage = createUsage();
  const renderedOutputs: [string, string][] = [];
  for (const [outKey, outExpr] of Object.entries(manifest.outputs ?? {}).sort(([a], [b]) =>
    a.localeCompare(b),
  )) {
    const code = renderExpr(outExpr, outputUsage, 4);
    for (const dep of outputUsage.deps) {
      if (!(dep in manifest.resources)) {
        throw new Error(
          `alchemy emit: stack output "${outKey}" references unknown or disabled resource "${dep}"`,
        );
      }
    }
    renderedOutputs.push([outKey, code]);
  }

  // Validate DAG and get topological order.
  const orderedKeys = topoSort(resourceKeys, edges);

  // Determine which resources are emitted as Effect Context.Service + Layer.effect.
  const isService = new Map<string, boolean>();
  for (const key of resourceKeys) {
    const res = manifest.resources[key]!;
    const hasDependents = (referencedBy.get(key)?.size ?? 0) > 0;
    isService.set(key, res.service ?? (hasDependents || res.kind !== "app"));
  }

  const targets: EmittedTarget[] = [];

  // Determine active providers (transitively expanding `dependsOn`) early so we
  // can emit scaffolded provider files before resources.
  const seedProviders = [
    ...new Set(orderedKeys.map((k) => manifest.resources[k]!.provider)),
  ].sort();
  if (
    manifest.stateBackend !== "local" &&
    manifest.stateBackend !== "hosted" &&
    manifest.stateBackend !== "configured" &&
    manifest.stateBackend in manifest.providers &&
    !seedProviders.includes(manifest.stateBackend)
  ) {
    seedProviders.push(manifest.stateBackend);
  }
  if (seedProviders.length === 0 && "cloudflare" in manifest.providers) {
    seedProviders.push("cloudflare");
  }
  const activeProviders = expandActiveProviders(seedProviders, manifest.providers);

  // Pass 1.5: emit scaffolded custom provider files (`provider.files`).
  const seenProviderRelPaths = new Set<string>();
  for (const pid of activeProviders) {
    const provider = manifest.providers[pid]!;
    for (const [rel, rawSource] of Object.entries(provider.files ?? {}).sort(([a], [b]) =>
      a.localeCompare(b),
    )) {
      const normRel = normalizePosix(rel);
      const relPath = `${outputDir}/${normRel}`;
      if (seenProviderRelPaths.has(relPath)) continue;
      seenProviderRelPaths.add(relPath);
      const targetId = normRel.startsWith("providers/") ? normRel : `providers/${normRel}`;
      const policy = resolvePolicy(targetId, undefined, manifest);
      const content = rawSource.endsWith("\n") ? rawSource : `${rawSource}\n`;
      targets.push({ id: targetId, relPath, content, sha256: sha256(content), policy });
    }
  }

  // Pass 2: emit one standalone TS file per resource (plus any component extraFiles).
  for (const key of orderedKeys) {
    const res = manifest.resources[key]!;
    const targetId = `resources/${key}`;
    const relPath = `${outputDir}/resources/${key}.ts`;
    const policy = resolvePolicy(targetId, res.codegen, manifest);

    const emitExtraFiles = () => {
      for (const [rel, rawSource] of Object.entries(res.extraFiles ?? {}).sort(([a], [b]) =>
        a.localeCompare(b),
      )) {
        const normRel = normalizePosix(rel);
        const extraId = `resources/${key}/${normRel}`;
        const extraRelPath = `${outputDir}/resources/${normRel}`;
        const extraPolicy = resolvePolicy(extraId, res.codegen, manifest);
        const extraContent = rawSource.endsWith("\n") ? rawSource : `${rawSource}\n`;
        targets.push({
          id: extraId,
          relPath: extraRelPath,
          content: extraContent,
          sha256: sha256(extraContent),
          policy: extraPolicy,
        });
      }
    };

    if (res.customSource) {
      const content = res.customSource.endsWith("\n") ? res.customSource : `${res.customSource}\n`;
      targets.push({ id: targetId, relPath, content, sha256: sha256(content), policy });
      emitExtraFiles();
      continue;
    }

    const provider = manifest.providers[res.provider];
    if (!provider) {
      throw new Error(
        `alchemy emit: resource "${key}" references unknown provider "${res.provider}"`,
      );
    }

    const usage = usages.get(key)!;
    const propsCode = propsCodes.get(key)!;
    const pascal = toPascalCase(key);
    const serviceMode = isService.get(key)!;

    const imports: ImportSpec[] = [
      {
        from: providerImportFrom(res.provider, provider, relPath, outputDir),
        namespace: provider.namespace,
      },
      ...(res.extraImports ?? []),
    ];
    if (usage.usesStage || res.namespace) {
      imports.push({ from: "alchemy", namespace: "Alchemy" });
    }
    if (usage.usesOutput) {
      imports.push({ from: "alchemy/Output", namespace: "Output" });
    }
    if (serviceMode) {
      imports.push({ from: "effect/Context", namespace: "Context" });
    }
    imports.push({ from: "effect/Effect", namespace: "Effect" });
    if (serviceMode) {
      imports.push({ from: "effect/Layer", namespace: "Layer" });
    }
    if (usage.usesRedacted) {
      imports.push({ from: "effect/Redacted", namespace: "Redacted" });
    }

    const sortedDeps = [...usage.deps].sort();
    for (const dep of sortedDeps) {
      imports.push({
        from: `./${dep}`,
        named: [toPascalCase(dep)],
      });
    }

    const bodyLines: string[] = [];
    if (usage.usesStage) {
      bodyLines.push("  const stage = yield* Alchemy.Stage;");
    }
    for (const dep of sortedDeps) {
      bodyLines.push(`  const ${toCamelCase(dep)} = yield* ${toPascalCase(dep)};`);
    }

    const callee = `${provider.namespace}.${res.construct}`;
    const callArgs = propsCode ? `${JSON.stringify(res.id)}, ${propsCode}` : JSON.stringify(res.id);
    const constructExpr = res.namespace
      ? `Alchemy.Namespace.push(${JSON.stringify(res.namespace)}, ${callee}(${callArgs}))`
      : `${callee}(${callArgs})`;

    bodyLines.push(`  return yield* ${constructExpr};`);

    const effectExpr = `Effect.gen(function* () {\n${bodyLines.join("\n")}\n})`;

    let body: string;
    if (serviceMode) {
      body = [
        `const make${pascal} = ${effectExpr};`,
        "",
        `export class ${pascal} extends Context.Service<`,
        `  ${pascal},`,
        `  Effect.Success<typeof make${pascal}>`,
        `>()(${JSON.stringify(pascal)}) {}`,
        "",
        `export const ${pascal}Live = Layer.effect(${pascal}, make${pascal});`,
      ].join("\n");
    } else {
      body = `export const ${pascal} = ${effectExpr};`;
    }

    const content = `${collectImports(imports)}\n\n${body}\n`;
    targets.push({ id: targetId, relPath, content, sha256: sha256(content), policy });
    emitExtraFiles();
  }

  // Pass 3: emit root `alchemy.run.ts` composing providers, state, Layer graph, apps, and outputs.
  const rootImports: ImportSpec[] = [{ from: "alchemy", namespace: "Alchemy" }];

  for (const pid of activeProviders) {
    const p = manifest.providers[pid]!;
    rootImports.push({
      from: providerImportFrom(pid, p, entrypoint, outputDir),
      namespace: p.namespace,
    });
  }

  let stateExpr: string;
  if (manifest.stateBackend === "local") {
    rootImports.push({ from: "alchemy/State", named: ["localState"] });
    stateExpr = "localState()";
  } else if (manifest.stateBackend === "configured") {
    const firstWithState = activeProviders.find((pid) => manifest.providers[pid]?.stateExpr);
    if (firstWithState) {
      stateExpr = manifest.providers[firstWithState]!.stateExpr!;
    } else {
      rootImports.push({ from: "alchemy/State", named: ["localState"] });
      stateExpr = "localState()";
    }
  } else if (
    manifest.stateBackend in manifest.providers &&
    manifest.providers[manifest.stateBackend]!.stateExpr
  ) {
    const stateProvider = manifest.providers[manifest.stateBackend]!;
    rootImports.push({
      from: providerImportFrom(manifest.stateBackend, stateProvider, entrypoint, outputDir),
      namespace: stateProvider.namespace,
    });
    stateExpr = stateProvider.stateExpr!;
  } else {
    rootImports.push({ from: "alchemy/State", named: ["localState"] });
    stateExpr = "localState()";
  }

  const serviceKeys = orderedKeys.filter((k) => isService.get(k));
  const leafKeys = orderedKeys.filter((k) => !isService.get(k));
  // Services that are directly referenced in outputs OR have no dependents at all must be yielded.
  const yieldedServiceKeys = serviceKeys.filter(
    (k) => outputUsage.deps.has(k) || (referencedBy.get(k)?.size ?? 0) === 0,
  );

  const needsLayer =
    activeProviders.length > 1 ||
    serviceKeys.length > 1 ||
    serviceKeys.some((k) => (edges.get(k)?.size ?? 0) > 0);
  if (needsLayer) {
    rootImports.push({ from: "effect/Layer", namespace: "Layer" });
  }
  rootImports.push({ from: "effect/Effect", namespace: "Effect" });
  if (outputUsage.usesOutput) {
    rootImports.push({ from: "alchemy/Output", namespace: "Output" });
  }
  if (outputUsage.usesRedacted) {
    rootImports.push({ from: "effect/Redacted", namespace: "Redacted" });
  }

  for (const key of serviceKeys) {
    const pascal = toPascalCase(key);
    const named = [`${pascal}Live`];
    if (yieldedServiceKeys.includes(key)) {
      named.unshift(pascal);
    }
    rootImports.push({
      from: relativeImport(entrypoint, `${outputDir}/resources/${key}.ts`),
      named,
    });
  }

  for (const key of leafKeys) {
    rootImports.push({
      from: relativeImport(entrypoint, `${outputDir}/resources/${key}.ts`),
      named: [toPascalCase(key)],
    });
  }

  // Build topo-ordered Layer expressions so nested service dependencies resolve cleanly.
  const layerLines: string[] = [];
  const resolvedLayerVar = new Map<string, string>();
  for (const key of serviceKeys) {
    const pascal = toPascalCase(key);
    const liveName = `${pascal}Live`;
    const deps = [...(edges.get(key) ?? [])].filter((d) => isService.get(d)).sort();
    if (deps.length === 0) {
      resolvedLayerVar.set(key, liveName);
    } else {
      const depExprs = deps.map((d) => resolvedLayerVar.get(d)!);
      const depLayer =
        depExprs.length === 1 ? depExprs[0]! : `Layer.mergeAll(${depExprs.join(", ")})`;
      const varName = `${toCamelCase(key)}Layer`;
      layerLines.push(`const ${varName} = ${liveName}.pipe(Layer.provide(${depLayer}));`);
      resolvedLayerVar.set(key, varName);
    }
  }

  let resourcesLayerDecl = "";
  if (serviceKeys.length === 1) {
    const single = resolvedLayerVar.get(serviceKeys[0]!)!;
    if (layerLines.length > 0) {
      resourcesLayerDecl = `${layerLines.join("\n")}\nconst Resources = ${single};\n\n`;
    } else {
      resourcesLayerDecl = `const Resources = ${single};\n\n`;
    }
  } else if (serviceKeys.length > 1) {
    const allVars = serviceKeys.map((k) => resolvedLayerVar.get(k)!);
    const prefix = layerLines.length > 0 ? `${layerLines.join("\n")}\n` : "";
    resourcesLayerDecl = `${prefix}const Resources = Layer.mergeAll(${allVars.join(", ")});\n\n`;
  }

  const providersCode = renderProvidersLayer(activeProviders, manifest.providers);

  const progLines: string[] = [];
  if (outputUsage.usesStage) {
    progLines.push("    const stage = yield* Alchemy.Stage;");
  }
  for (const key of yieldedServiceKeys) {
    const varName = toCamelCase(key);
    if (outputUsage.deps.has(key)) {
      progLines.push(`    const ${varName} = yield* ${toPascalCase(key)};`);
    } else {
      progLines.push(`    yield* ${toPascalCase(key)};`);
    }
  }
  for (const key of leafKeys) {
    const varName = toCamelCase(key);
    if (outputUsage.deps.has(key)) {
      progLines.push(`    const ${varName} = yield* ${toPascalCase(key)};`);
    } else {
      progLines.push(`    yield* ${toPascalCase(key)};`);
    }
  }
  if (renderedOutputs.length > 0) {
    progLines.push("    return {");
    for (const [k, v] of renderedOutputs) {
      progLines.push(`      ${formatKey(k)}: ${v},`);
    }
    progLines.push("    };");
  } else {
    progLines.push("    return {};");
  }

  const programExpr =
    serviceKeys.length > 0
      ? `Effect.gen(function* () {\n${progLines.join("\n")}\n  }).pipe(Effect.provide(Resources))`
      : `Effect.gen(function* () {\n${progLines.join("\n")}\n  })`;

  const preamble =
    manifest.envLoader?.enable && manifest.envLoader.snippet.trim()
      ? `\n${manifest.envLoader.snippet.trim()}\n`
      : "";

  const rootContent = [
    collectImports(rootImports),
    preamble ? preamble.trimEnd() : null,
    "",
    `${resourcesLayerDecl}export default Alchemy.Stack(`,
    `  ${JSON.stringify(manifest.projectName)},`,
    "  {",
    `    providers: ${providersCode},`,
    `    state: ${stateExpr},`,
    "  },",
    `  ${programExpr},`,
    ");",
    "",
  ]
    .filter((line) => line !== null)
    .join("\n");

  const entryPolicy = resolvePolicy("entrypoint", undefined, manifest);
  targets.push({
    id: "entrypoint",
    relPath: entrypoint,
    content: rootContent,
    sha256: sha256(rootContent),
    policy: entryPolicy,
  });

  return targets;
}

if (import.meta.main) {
  const [manifestPath, outDir] = process.argv.slice(2);
  if (!manifestPath || !outDir) {
    console.error("Usage: emit.ts <manifest.json> <outDir>");
    process.exit(2);
  }
  const manifest = JSON.parse(readFileSync(manifestPath, "utf8")) as ManifestIR;
  const targets = emitStack(manifest);
  const filesRoot = resolve(outDir, "files");
  mkdirSync(filesRoot, { recursive: true });

  const index = targets.map((t) => {
    const dest = resolve(filesRoot, t.relPath);
    mkdirSync(dirname(dest), { recursive: true });
    writeFileSync(dest, t.content, "utf8");
    return {
      id: t.id,
      relPath: t.relPath,
      storePath: dest,
      sha256: t.sha256,
      policy: t.policy,
    };
  });

  writeFileSync(resolve(outDir, "targets.json"), `${JSON.stringify(index, null, 2)}\n`, "utf8");
}
