// Cargo wrappers. Deliberately minimal: only clippy and nextest, both with
// just package-selection knobs. Everything else (build, run, add/remove,
// fmt, doc, tree, metadata) is either redundant with these two, mutating,
// or handled elsewhere (e.g. formatting flows through `jj fix`). Add more
// subcommands here as concrete needs come up.
//
// Each tool takes an optional `path` (mapped to `--manifest-path`) for
// out-of-tree invocation; otherwise cargo runs in `ctx.cwd`. It's named
// `path` rather than `manifestPath` so the permission system's access-intent
// extractor gates it (see the note on `StructuredCliToolDef`).

import { Text } from "@earendil-works/pi-tui";
import { Type, type Static } from "typebox";
import { dirname, join } from "node:path";
import {
  buildDefaultSpec,
  type CliToolDetails,
  commandOk,
  type CliToolDef,
  expandTilde,
  type StructuredCliToolDef,
} from "./shared";

const manifestPath = {
  path: Type.Optional(
    Type.String({
      description:
        "Crate/workspace directory or its Cargo.toml (--manifest-path). " +
        "Defaults to the manifest found from the working directory.",
    }),
  ),
};

/**
 * Map the `path` param to `--manifest-path`, accepting either the manifest
 * itself or its directory. Decided by name rather than by stat-ing, since
 * relative paths resolve against `ctx.cwd`, which isn't visible here.
 */
function manifestPathArgs(p: { path?: string }): string[] {
  if (p.path === undefined) return [];
  const path = expandTilde(p.path);
  const manifest = path.endsWith(".toml") ? path : join(path, "Cargo.toml");
  return ["--manifest-path", manifest];
}

const packageSelection = {
  packages: Type.Optional(
    Type.Array(Type.String(), {
      description:
        "Restrict to these workspace members (-p <package> for each).",
    }),
  ),
  workspace: Type.Optional(
    Type.Boolean({
      description: "Run against every workspace member (--workspace).",
    }),
  ),
};

function packageSelectionArgs(p: {
  packages?: string[];
  workspace?: boolean;
}): string[] {
  const args: string[] = [];
  if (p.workspace) args.push("--workspace");
  for (const pkg of p.packages ?? []) args.push("-p", pkg);
  return args;
}

// --- cargo clippy --------------------------------------------------------

const clippyParams = Type.Object({
  ...manifestPath,
  ...packageSelection,
});

export const cargoClippyTool: StructuredCliToolDef<typeof clippyParams> = {
  name: "cargo-clippy",
  label: "cargo clippy",
  command: "cargo",
  partialLabel: "Linting…",
  description:
    "Lint and type-check a Rust crate or workspace with clippy (all targets).",
  timeoutMs: 120_000,
  parameters: clippyParams,
  buildArgs(p) {
    return [
      "clippy",
      "--all-targets",
      ...manifestPathArgs(p),
      ...packageSelectionArgs(p),
    ];
  },
};

// --- cargo metadata (dependency source path) -----------------------------

const dependencyPathParams = Type.Object({
  packages: Type.Array(Type.String(), {
    minItems: 1,
    description:
      "Names of the dependency crates to locate (e.g. `serde`, `tokio`).",
  }),
  ...manifestPath,
});

interface CargoMetadataPackage {
  name?: unknown;
  version?: unknown;
  manifest_path?: unknown;
}

/** One resolved crate: its name, version and on-disk source directory. */
interface DependencyMatch {
  name: string;
  version: string;
  dir: string;
}

/**
 * Extra details attached under `details.dependencyPath` so `renderResult`
 * can present the resolved directories instead of the raw `cargo metadata`
 * JSON (which is huge and useless to show).
 */
export interface DependencyPathExtraDetails {
  dependencyPath: {
    matches: DependencyMatch[];

    /** Requested crates not present in the dependency graph. */
    missing: string[];
  };
}

type DependencyPathDetails = CliToolDetails & DependencyPathExtraDetails;

/**
 * Resolve dependency crates' on-disk source directories via `cargo metadata`.
 * Returns the directory containing each matching package's `Cargo.toml` (its
 * source lives alongside the manifest), one line per version present in the
 * dependency graph. Read-only: purely a lookup so the agent can then `read`
 * the dependencies' source to understand their API.
 */
export const cargoDependencyPathTool: StructuredCliToolDef<
  typeof dependencyPathParams
> = {
  name: "cargo-dependency-path",
  label: "cargo metadata",
  command: "cargo",
  partialLabel: "Resolving…",
  description:
    "Locate dependency crates' on-disk source directories (the ones holding " +
    "their Cargo.toml) so you can read their source, for every version in " +
    "the dependency graph. Downloads missing crates, so for a crate you " +
    "are about to use, add it to Cargo.toml first and locate it here " +
    "rather than browsing its source on GitHub or docs.rs.",
  timeoutMs: 60_000,
  parameters: dependencyPathParams,
  buildArgs(p) {
    return ["metadata", "--format-version=1", ...manifestPathArgs(p)];
  },
  // Present the user's intent (which crates) rather than the raw invocation,
  // which is identical for every lookup.
  displayArgs(p) {
    return [
      "metadata",
      "--format-version=1",
      ...manifestPathArgs(p),
      `# ${p.packages.join(" ")}`,
    ];
  },
  postProcess(raw) {
    const { packages: names } = raw.params as Static<
      typeof dependencyPathParams
    >;
    if (raw.exitCode !== 0) {
      return {
        content:
          raw.stderr.trim() ||
          `cargo metadata failed (exit ${raw.exitCode ?? "unknown"}).`,
        isError: true,
      };
    }
    let meta: { packages?: CargoMetadataPackage[] };
    try {
      meta = JSON.parse(raw.stdout);
    } catch (e) {
      return {
        content: `Failed to parse cargo metadata output: ${(e as Error).message}`,
        isError: true,
      };
    }
    const packages = Array.isArray(meta.packages) ? meta.packages : [];
    const matches: DependencyMatch[] = [];
    const missing: string[] = [];
    for (const name of names) {
      const found = packages.filter((p) => p.name === name);
      if (found.length === 0) missing.push(name);
      for (const p of found) {
        matches.push({
          name,
          version: String(p.version),
          dir: dirname(String(p.manifest_path)),
        });
      }
    }
    const missingLines = missing.map(
      (name) => `No dependency named "${name}" found in the metadata graph.`,
    );
    if (matches.length === 0) {
      return { content: missingLines.join("\n"), isError: true };
    }
    const content = [
      ...matches.map((m) => `${m.name} ${m.version}\t${m.dir}`),
      ...missingLines,
    ].join("\n");
    return {
      content,
      details: { dependencyPath: { matches, missing } },
    };
  },
  renderResult(result, opts, theme, context) {
    const details = result.details as DependencyPathDetails | undefined;
    const dep = details?.dependencyPath;

    // No structured data (error path, or parse failure): fall back to the
    // shared default spec, but from the post-processed content rather than
    // the raw metadata JSON. The default spec reads details.stdout, so swap
    // in the LLM-facing content for display.
    if (!dep) {
      const contentText = (result.content ?? [])
        .filter((p): p is { type: "text"; text: string } => p.type === "text")
        .map((p) => p.text)
        .join("\n");
      const patched = {
        ...result,
        details: details
          ? { ...details, stdout: contentText, stderr: "" }
          : details,
      };
      return buildDefaultSpec(
        patched as unknown as Parameters<typeof buildDefaultSpec>[0],
        opts,
        theme,
        context,
      );
    }

    let summary = theme.fg(
      "success",
      `${dep.matches.length} version${dep.matches.length === 1 ? "" : "s"}`,
    );
    if (dep.missing.length > 0) {
      summary += theme.fg("warning", `, ${dep.missing.length} not found`);
    }
    const outLines = [
      ...dep.matches.map(
        (m) =>
          `${theme.fg("accent", `${m.name} ${m.version}`)}  ` +
          theme.fg("dim", m.dir),
      ),
      ...dep.missing.map((name) => theme.fg("warning", `${name}: not found`)),
    ];
    return {
      summary,
      output: new Text(outLines.join("\n"), 0, 0),
      outputLines: outLines.length,
    };
  },
};

// --- cargo nextest run ---------------------------------------------------

const nextestParams = Type.Object({
  ...manifestPath,
  ...packageSelection,
});

export const cargoNextestTool: StructuredCliToolDef<typeof nextestParams> = {
  name: "cargo-test",
  label: "cargo nextest",
  command: "cargo",
  partialLabel: "Testing…",
  description: "Run the test suite for a Rust crate or workspace.",
  timeoutMs: 180_000,
  parameters: nextestParams,
  buildArgs(p) {
    return [
      "nextest",
      "run",
      ...manifestPathArgs(p),
      ...packageSelectionArgs(p),
    ];
  },
};

/**
 * Return the subset of cargo tools whose underlying binaries exist. If
 * `cargo` itself is missing we register nothing (not a Rust dev env). If
 * `cargo nextest` is missing we still register clippy and warn once so the
 * gap is visible on extension load.
 */
export function getCargoTools(): CliToolDef[] {
  if (!commandOk("cargo", ["--version"])) return [];
  const tools: CliToolDef[] = [cargoClippyTool, cargoDependencyPathTool];
  if (commandOk("cargo", ["nextest", "--version"])) {
    tools.push(cargoNextestTool);
  } else {
    console.warn(
      "[cli-tools] cargo is available but `cargo nextest` is not; " +
        "skipping cargo-test. Install cargo-nextest to enable it.",
    );
  }
  return tools;
}
