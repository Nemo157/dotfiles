// jq wrapper: read-only JSON querying from a file or inline text.
//
// jq is intrinsically side-effect free — it writes only to stdout and has no
// file/network access — so the permission config treats it like rg/fd. The
// `path` param still feeds the permission system's input.path convention (the
// `path` and `external_directory` gates apply to it), while the `input` param
// pipes inline JSON through stdin, which the shared runner only wires up when
// a tool declares a `stdin` producer (see shared.ts).

import { Type, type Static } from "typebox";
import {
  commandOk,
  expandTilde,
  type CliToolDef,
  type JsonValue,
  type StructuredCliToolDef,
} from "./shared";

const jqParams = Type.Object({
  filter: Type.Optional(
    Type.String({
      description:
        "jq program/expression to run. Omit to pretty-print (default `.`).",
    }),
  ),
  path: Type.Optional(
    Type.String({
      description:
        "JSON file to query. Mutually exclusive with `input` (path wins if both arrive).",
    }),
  ),
  input: Type.Optional(
    Type.String({
      description:
        "Inline JSON text to query instead of a file (piped to jq via stdin). " +
        "Use when the JSON is already in context, e.g. from another tool's output.",
    }),
  ),
  raw: Type.Optional(
    Type.Boolean({
      description:
        "Raw string output (-r): strings emitted unquoted, unescaped.",
    }),
  ),
  compact: Type.Optional(
    Type.Boolean({
      description:
        "Compact output (-c): one JSON value per line instead of pretty-printing.",
    }),
  ),
  slurp: Type.Optional(
    Type.Boolean({
      description:
        "Slurp all inputs into a single array first (-s); useful for JSONL.",
    }),
  ),
  schema: Type.Optional(
    Type.Boolean({
      description:
        "Summarise the structure of the result instead of returning it: " +
        "values become type names (unions like `number|string`), array " +
        "elements merge into one shape, `key?` marks keys missing or null " +
        "in some samples, and map-like objects collapse to a single " +
        "`<key>` entry. Applied after `filter`.",
    }),
  ),
  args: Type.Optional(
    // An object with `additionalProperties` rather than `Type.Record`: the
    // latter emits `patternProperties`, which codemode renders as
    // `{ [key: string]: unknown }`.
    Type.Object(
      {},
      {
        additionalProperties: Type.String(),
        description:
          "Named string args bound as $name in the filter (jq --arg).",
      },
    ),
  ),
});

const jqOutput = Type.Object({
  values: Type.Array(Type.Unknown(), {
    description:
      "Each value jq emitted, parsed. With `raw`, the output lines as strings.",
  }),
});

/**
 * Split jq's output (a newline-separated stream of pretty-printed or compact
 * JSON values) into the raw text of each top-level value. Newlines can only
 * appear between tokens, so a value ends at the first newline at depth 0.
 */
function splitJsonStream(text: string): string[] {
  const out: string[] = [];
  let depth = 0;
  let inString = false;
  let escaped = false;
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (inString) {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') inString = false;
    } else if (c === '"') inString = true;
    else if (c === "{" || c === "[") depth++;
    else if (c === "}" || c === "]") depth--;
    else if (c === "\n" && depth === 0) {
      out.push(text.slice(start, i));
      start = i + 1;
    }
  }
  out.push(text.slice(start));
  return out.filter((s) => s.trim().length > 0);
}

function parseJqOutput(stdout: string, raw: boolean): JsonValue {
  const lines = () => stdout.split("\n").filter((l) => l.length > 0);
  if (raw) return { values: lines() };
  try {
    return {
      values: splitJsonStream(stdout).map((s) => JSON.parse(s) as JsonValue),
    };
  } catch {
    // Shouldn't happen for jq's own output; degrade to plain lines.
    return { values: lines() };
  }
}

/**
 * jq definition reducing a value to its shape:
 *
 * - Scalars become their type name; conflicting types merge into a union
 *   such as `"number|string"` (also `"object|string"` etc., dropping the
 *   structure, when a scalar meets an object or array).
 * - Arrays become a single merged element shape, plus `"null"` when some
 *   elements are null.
 * - Objects keep their keys; when merging, a key that is missing or null in
 *   some samples gets a `?` suffix and the non-null shape.
 * - Map-like objects (data as keys) collapse to a single `<key>` entry: at
 *   least two keys whose non-null values share one kind, and either many
 *   keys, a key that isn't identifier-like, or at least three identical
 *   object/array values. `<key>?` means map values may be null.
 *
 * `_m(null)` normalises a fresh shape; `_m($b)` merges two shapes.
 */
const SCHEMA_DEF = `def _m($b):
  def kind:
    if type == "object" then "object"
    elif type == "array" then "array"
    else . end;
  def keyed:
    to_entries
    | map({
        k: (.key | rtrimstr("?")),
        o: (.key | endswith("?")),
        n: (.key == "<key>?"),
        s: .value
      });
  def fold: reduce .[1:][] as $x (.[0]; _m($x));
  def elems:
    map(select(. != "null")) as $xs
    | (if $xs == [] then [] else [$xs | fold] end)
      + (if any(.[]; . == "null") then ["null"] else [] end);
  def mapify:
    keyed as $e
    | [$e[].s | select(. != "null")] as $vs
    | ($vs | map(kind) | unique) as $kinds
    | if any($e[]; .k == "<key>")
        or ($e | length) >= 2 and ($kinds | length) == 1
        and (($e | length) >= 8
          or any($e[]; .k | test("^[A-Za-z_][A-Za-z0-9_]*$") | not)
          or (($kinds[0] | IN("object", "array"))
            and ($e | length) >= 3
            and ($vs | unique | length) == 1))
      then {("<key>" + (if any($e[]; .n or .s == "null") then "?" else "" end)):
        ($vs | fold)}
      else . end;
  def entry($x; $y):
    if $x == null then $y + {o: true}
    elif $y == null then $x + {o: true}
    elif $x.s == "null" and $y.s != "null" then $y + {o: true, n: true}
    elif $y.s == "null" and $x.s != "null" then $x + {o: true, n: true}
    else {s: ($x.s | _m($y.s)), o: ($x.o or $y.o), n: ($x.n or $y.n)} end;
  def objmerge:
    keyed as $ea
    | ($b | keyed) as $eb
    | ([$ea[].k] + ([$eb[].k] - [$ea[].k])) as $ks
    | reduce $ks[] as $k ({};
        entry(
          ($ea | map(select(.k == $k)))[0];
          ($eb | map(select(.k == $k)))[0]
        ) as $r
        | (if $k == "<key>" then $r.n else $r.o end) as $opt
        | . + {($k + (if $opt then "?" else "" end)): $r.s})
    | mapify;
  if $b == null then
    if type == "object" then mapify
    elif type == "array" then elems
    else . end
  elif type == "object" and ($b | type) == "object" then objmerge
  elif type == "array" and ($b | type) == "array" then . + $b | elems
  elif . == $b then .
  else [(kind, ($b | kind)) | split("|")[]] | unique | join("|")
  end;
def schema:
  if type == "object" then with_entries(.value |= schema) | _m(null)
  elif type == "array" then map(schema) | _m(null)
  else type end;`;

function buildJqArgs(p: Static<typeof jqParams>, display = false): string[] {
  const args: string[] = [];
  if (p.raw) args.push("-r");
  if (p.compact) args.push("-c");
  if (p.slurp) args.push("-s");
  for (const [name, value] of Object.entries(p.args ?? {})) {
    if (typeof value === "string") args.push("--arg", name, value);
  }
  // `--` terminates jq's option parsing (jq 1.7+), so filter and path are
  // always taken positionally even when they start with `-`: jq picks its
  // program as the first positional argument and the rest as input files.
  // Without it a filter like `-c` would silently be parsed as an option.
  args.push("--");
  const filter = p.filter ?? ".";
  if (!p.schema) args.push(filter);
  // The header line shows `schema` as if it were a builtin rather than
  // repeating its whole definition on every call.
  else if (display) args.push(`(${filter}) | schema`);
  else args.push(`${SCHEMA_DEF}\n(${filter}\n) | schema`);
  if (p.path !== undefined) args.push(expandTilde(p.path));
  return args;
}

export const jqTool: StructuredCliToolDef<typeof jqParams> = {
  name: "jq",
  label: "jq (JSON processor)",
  command: "jq",
  description:
    "Query or transform JSON with jq. Reads a JSON file (`path`) or inline " +
    "JSON text (`input`), applies the jq `filter` expression, and returns the " +
    "result. Read-only: jq never modifies files. Reach for it on lockfiles " +
    "(flake.lock, Cargo.lock, package-lock.json), JSONL, and structured data " +
    "too large to read whole. Omit `filter` to pretty-print. Use `schema` " +
    "to see the structure of an unfamiliar document before querying it, " +
    "`raw` to get unquoted strings, `slurp` for JSONL inputs, `args` to " +
    "bind $variables.",
  parameters: jqParams,
  outputSchema: jqOutput,
  structured(raw) {
    const p = raw.params as Static<typeof jqParams>;
    return parseJqOutput(raw.stdout, p.raw === true);
  },
  buildArgs: (p) => buildJqArgs(p),
  displayArgs: (p) => buildJqArgs(p, true),
  stdin(p) {
    // jq would concatenate stdin inputs with file inputs; when both arrive
    // prefer the explicit file and drop the inline text.
    return p.path !== undefined ? undefined : p.input;
  },
};

/**
 * Return the jq tool when its binary exists; register nothing otherwise.
 */
export function getJqTools(): CliToolDef[] {
  if (!commandOk("jq", ["--version"])) return [];
  return [jqTool];
}
