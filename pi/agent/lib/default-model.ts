import type { ExtensionContext } from "@earendil-works/pi-coding-agent";
import catalog from "../model-roles.json" with { type: "json" };
import type { ProviderName, UsageRow } from "./provider-usage.ts";

type ModelRef = { provider: string; id: string };

const parseRef = (value: string): ModelRef => {
  const slash = value.indexOf("/");
  return { provider: value.slice(0, slash), id: value.slice(slash + 1) };
};

const CODEX_ROLE = parseRef(catalog.roles["interactive.codex"].pi);
const CLAUDE_ROLE = parseRef(catalog.roles["interactive.claude"].pi);

// "5-5" -> 1011. Minor stays below 100 so major always wins, and the last bit
// prefers "6-0" over "6" like `sort -V` in resolve-model.sh. At most 3 major
// digits keeps dated snapshots out.
const versionKey = (id: string, prefix: string) => {
  if (!id.startsWith(prefix)) return undefined;
  const match = id.slice(prefix.length).match(/^(\d{1,3})(?:-(\d{1,2}))?$/);
  if (!match) return undefined;
  const minor = match[2] === undefined ? 0 : 1;
  return (Number(match[1]) * 100 + Number(match[2] ?? 0)) * 2 + minor;
};

// Mirrors resolve-model.sh: "claude-code/<family>-latest" picks the newest
// registered "<family>-X[-Y]". Other providers keep real "-latest" ids.
export const resolveLatest = (
  ref: ModelRef,
  models: readonly ModelRef[],
): ModelRef | undefined => {
  if (ref.provider !== "claude-code" || !ref.id.endsWith("-latest")) {
    return ref;
  }
  const prefix = ref.id.slice(0, -"latest".length);
  const ranked = models
    .filter((model) => model.provider === ref.provider)
    .flatMap((model) => {
      const key = versionKey(model.id, prefix);
      return key === undefined ? [] : [{ model, key }];
    })
    .sort((a, b) => b.key - a.key);
  return ranked[0]?.model;
};

const SESSION_FLAGS = [
  "--continue",
  "-c",
  "--resume",
  "-r",
  "--session",
  "--fork",
];
const MODEL_FLAGS = ["--model", "--models", "--provider", "--api-key"];

// argv[0] is the runtime and [1] the script; only options before "--" count.
const hasFlag = (argv: readonly string[], flags: readonly string[]) => {
  const end = argv.indexOf("--");
  return argv.slice(2, end === -1 ? undefined : end).some((arg) =>
    flags.some((flag) => arg === flag || arg.startsWith(`${flag}=`))
  );
};

const isBootstrap = (model: ModelRef | undefined) =>
  model?.provider === CODEX_ROLE.provider && model.id === CODEX_ROLE.id;

// Cheap checks run first so session history is read only for fresh TUI starts.
export const startupEligible = (
  reason: string,
  ctx: ExtensionContext,
  argv: readonly string[] = process.argv,
) => {
  if (ctx.mode !== "tui") return false;
  const fresh = reason === "new" ||
    (reason === "startup" && !hasFlag(argv, SESSION_FLAGS));
  if (
    !fresh || hasFlag(argv, MODEL_FLAGS) || ctx.scopedModels.length > 0 ||
    !isBootstrap(ctx.model)
  ) {
    return false;
  }
  return !ctx.sessionManager.getEntries().some((entry) =>
    entry.type === "message"
  );
};

const weeklyRemaining = (row: UsageRow | undefined) =>
  row?.status === "ok"
    ? row.windows.find((window) => window.label === "7d")?.remainingPercent
    : undefined;

// Claude wins only if strictly higher. Unknown Claude wins only over a zero
// Codex; ties, both unknown, and both zero keep the bootstrap.
export const chooseStartupModel = (
  rows: ReadonlyMap<ProviderName, UsageRow>,
): ModelRef | undefined => {
  const claude = weeklyRemaining(rows.get("Claude"));
  const codex = weeklyRemaining(rows.get("Codex"));
  const preferClaude = claude === undefined
    ? codex === 0
    : claude > (codex ?? 0);
  return preferClaude ? CLAUDE_ROLE : undefined;
};
