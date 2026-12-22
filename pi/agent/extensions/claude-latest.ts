import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Virtual `claude-code/claude-<family>-latest` models route each request to the
// newest installed `claude-<family>-<major>[-<minor>]`, so the catalog never
// needs a bump when Claude Code ships a new version.
const PROVIDER = "claude-code";
const FAMILIES = ["fable", "opus", "sonnet", "haiku"] as const;
const THINKING_LEVELS = [
  "off",
  "minimal",
  "low",
  "medium",
  "high",
  "xhigh",
  "max",
] as const;

// Major and minor are 1-2 digits, so dated snapshots such as `-20251001`
// never match in either position.
export const modelVersion = (family: string, id: string) => {
  const match = new RegExp(`^claude-${family}-(\\d{1,2})(?:-(\\d{1,2}))?$`, "u")
    .exec(id);
  return match ? [Number(match[1]), Number(match[2] ?? 0)] as const : undefined;
};

export const pickLatest = <T extends { provider: string; id: string }>(
  family: string,
  models: readonly T[],
): T | undefined => {
  let best: { model: T; version: readonly [number, number] } | undefined;
  for (const model of models) {
    if (model.provider !== PROVIDER) continue;
    const version = modelVersion(family, model.id);
    if (!version) continue;
    if (
      !best || version[0] > best.version[0] ||
      (version[0] === best.version[0] && version[1] > best.version[1])
    ) {
      best = { model, version };
    }
  }
  return best?.model;
};

export default (pi: ExtensionAPI) => {
  for (const family of FAMILIES) {
    pi.registerVirtualModel({
      provider: PROVIDER,
      id: `claude-${family}-latest`,
      name: `Claude ${family[0].toUpperCase()}${family.slice(1)} (latest)`,
      thinkingLevels: THINKING_LEVELS,
      contextWindow: 1_000_000,
      maxTokens: 128_000,
      route(request, ctx) {
        const model = pickLatest(family, ctx.modelRegistry.getAll());
        if (!model) throw new Error(`no ${PROVIDER}/claude-${family}-* model`);
        return { model, thinkingLevel: request.thinkingLevel };
      },
    });
  }
};
