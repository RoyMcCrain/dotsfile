import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Virtual `openai/gpt-<family>-latest` models route each request to the newest
// installed `gpt-<major>[.<minor>]-<family>`. Codex CLI is not covered: its
// ChatGPT-account catalog lags behind the API and rejects newer ids.
const PROVIDER = "openai";
const FAMILIES = ["astra", "sol", "terra", "luna"] as const;
const CONTEXT_WINDOWS = {
  astra: 500_000,
  sol: 500_000,
  terra: 272_000,
  luna: 272_000,
};
const THINKING_LEVELS = [
  "off",
  "minimal",
  "low",
  "medium",
  "high",
  "xhigh",
  "max",
] as const;

// Exact match keeps variants such as `-healthcare` and dated snapshots out.
export const modelVersion = (family: string, id: string) => {
  const match = new RegExp(`^gpt-(\\d+)(?:\\.(\\d+))?-${family}$`, "u").exec(id);
  return match ? [Number(match[1]), Number(match[2] ?? 0)] as const : undefined;
};

export const pickLatest = <T extends { provider: string; id: string }>(
  family: string,
  models: readonly T[],
): T | undefined =>
  models
    .flatMap((model) => {
      const version = modelVersion(family, model.id);
      return model.provider === PROVIDER && version ? [{ model, version }] : [];
    })
    .sort((a, b) => b.version[0] - a.version[0] || b.version[1] - a.version[1])
    .at(0)?.model;

export default (pi: ExtensionAPI) => {
  for (const family of FAMILIES) {
    pi.registerVirtualModel({
      provider: PROVIDER,
      id: `gpt-${family}-latest`,
      name: `GPT ${family[0].toUpperCase()}${family.slice(1)} (latest)`,
      thinkingLevels: THINKING_LEVELS,
      contextWindow: CONTEXT_WINDOWS[family],
      maxTokens: 128_000,
      route(request, ctx) {
        const model = pickLatest(family, ctx.modelRegistry.getAll());
        if (!model) throw new Error(`no ${PROVIDER}/gpt-*-${family} model`);
        return { model, thinkingLevel: request.thinkingLevel };
      },
    });
  }
};
