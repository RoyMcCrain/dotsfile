import { type ExtensionAPI, ModelRuntime } from "@earendil-works/pi-coding-agent";

const astraModel = /^gpt-\d+(?:\.\d+)*-astra(?:-|$)/u;

const withAstraContext = <T extends { id: string; type?: string }>(model: T) => {
  if (model.type && model.type !== "chat") return model;
  if (!astraModel.test(model.id)) return model;
  return { ...model, contextWindow: 500_000 };
};

export default async (pi: ExtensionAPI) => {
  // Get the built-in provider without applying models.json twice.
  const runtime = await ModelRuntime.create({ modelsPath: null, refreshOnCreate: false });
  const provider = runtime.getProvider("openai");
  if (!provider) return;

  pi.registerProvider({
    ...provider,
    getModels: () => provider.getModels().map(withAstraContext),
    getAllModels: () => (provider.getAllModels?.() ?? provider.getModels()).map(withAstraContext),
  });
};
