import { test } from "bun:test";
import { deepEqual as assertEquals } from "node:assert/strict";
import openaiLatest, { pickLatest } from "../extensions/openai-latest.ts";

const model = (id: string, provider = "openai") => ({ provider, id });

test("pickLatest compares versions numerically and skips variants and other providers", () => {
  const models = [
    model("gpt-6-astra"),
    model("gpt-6.10-astra"),
    model("gpt-6.3-astra"),
    model("gpt-7-astra-healthcare"),
    model("gpt-7-astra-2027-01-01"),
    model("gpt-9-astra", "openai-codex"),
    model("gpt-astra-latest"),
    model("gpt-6.1-sol"),
    model("gpt-6.2-sol"),
    model("gpt-5.6-terra"),
    model("gpt-6.1-terra"),
    model("gpt-6-luna"),
  ];
  assertEquals(pickLatest("astra", models), model("gpt-6.10-astra"));
  assertEquals(pickLatest("luna", models), model("gpt-6-luna"));
  assertEquals(pickLatest("sol", models), model("gpt-6.2-sol"));
  assertEquals(pickLatest("terra", models), model("gpt-6.1-terra"));
  assertEquals(pickLatest("nova", models), undefined);
});

test("registers latest virtual models that route with the requested thinking level", () => {
  const registered: Array<{ id: string; route: Function }> = [];
  openaiLatest({ registerVirtualModel: (m: never) => registered.push(m) } as never);
  assertEquals(registered.map((m) => m.id), [
    "gpt-astra-latest",
    "gpt-sol-latest",
    "gpt-terra-latest",
    "gpt-luna-latest",
  ]);

  const ctx = { modelRegistry: { getAll: () => [model("gpt-6-astra"), model("gpt-6.3-astra")] } };
  assertEquals(registered[0].route({ thinkingLevel: "max" }, ctx), {
    model: model("gpt-6.3-astra"),
    thinkingLevel: "max",
  });
});
