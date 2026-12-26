import type { ExtensionContext } from "@earendil-works/pi-coding-agent";
import catalog from "../model-roles.json" with { type: "json" };
import type { ProviderName, UsageRow } from "./provider-usage.ts";
import { isExpiringSoon } from "./expiring-quota.ts";

type ModelRef = { provider: string; id: string };

const parseRef = (value: string): ModelRef => {
  const slash = value.indexOf("/");
  return { provider: value.slice(0, slash), id: value.slice(slash + 1) };
};

const CODEX_ROLE = parseRef(catalog.roles["interactive.codex"].pi);
const CLAUDE_ROLE = parseRef(catalog.roles["interactive.claude"].pi);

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

const weeklyWindow = (row: UsageRow | undefined) =>
  row?.status === "ok"
    ? row.windows.find((window) => window.label === "7d")
    : undefined;

// An exhausted window blocks requests even when weekly quota remains.
const isExpiring = (row: UsageRow | undefined, now: number) =>
  row?.status === "ok" &&
  row.windows.every((window) => window.remainingPercent > 0) &&
  isExpiringSoon(weeklyWindow(row), now);

// A unique expiring weekly quota wins; otherwise Claude wins only if strictly
// higher. Unknown Claude wins only over zero Codex; ties keep the bootstrap.
export const chooseStartupModel = (
  rows: ReadonlyMap<ProviderName, UsageRow>,
  now = Date.now(),
): ModelRef | undefined => {
  const claudeRow = rows.get("Claude");
  const codexRow = rows.get("Codex");
  const claudeExpiring = isExpiring(claudeRow, now);
  const codexExpiring = isExpiring(codexRow, now);
  if (claudeExpiring !== codexExpiring) {
    return claudeExpiring ? CLAUDE_ROLE : undefined;
  }
  const claude = weeklyWindow(claudeRow)?.remainingPercent;
  const codex = weeklyWindow(codexRow)?.remainingPercent;
  const preferClaude = claude === undefined
    ? codex === 0
    : claude > (codex ?? 0);
  return preferClaude ? CLAUDE_ROLE : undefined;
};
