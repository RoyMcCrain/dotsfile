import { test } from "bun:test";
import { deepEqual as assertEquals } from "node:assert/strict";
import claudeLatest, { modelVersion, pickLatest } from "../extensions/claude-latest.ts";

const model = (id: string, provider = "claude-code") => ({ provider, id });

test("modelVersion parses major and optional minor, rejecting dated snapshots", () => {
  assertEquals(modelVersion("fable", "claude-fable-5"), [5, 0]);
  assertEquals(modelVersion("fable", "claude-fable-5-2"), [5, 2]);
  assertEquals(modelVersion("opus", "claude-opus-10-11"), [10, 11]);
  assertEquals(modelVersion("opus", "claude-opus-4-5-20251001"), undefined);
  assertEquals(modelVersion("opus", "claude-opus-20251001"), undefined);
  assertEquals(modelVersion("opus", "claude-opus-latest"), undefined);
  assertEquals(modelVersion("opus", "claude-fable-5"), undefined);
});

test("pickLatest compares versions numerically within the claude-code provider", () => {
  const models = [
    model("claude-fable-5"),
    model("claude-fable-5-10"),
    model("claude-fable-5-2"),
    model("claude-fable-9", "anthropic"),
    model("claude-fable-latest"),
    model("claude-fable-20991231"),
    model("claude-opus-6"),
  ];
  assertEquals(pickLatest("fable", models), model("claude-fable-5-10"));
  assertEquals(pickLatest("opus", models), model("claude-opus-6"));
  assertEquals(pickLatest("sonnet", models), undefined);
});

test("registers latest virtual models that route with the requested thinking level", () => {
  const registered: Array<{ id: string; route: Function }> = [];
  claudeLatest({ registerVirtualModel: (m: never) => registered.push(m) } as never);
  assertEquals(registered.map((m) => m.id), [
    "claude-fable-latest",
    "claude-opus-latest",
    "claude-sonnet-latest",
    "claude-haiku-latest",
  ]);

  const ctx = {
    modelRegistry: {
      getAll: () => [model("claude-opus-5-5"), model("claude-opus-5"), model("claude-fable-5-1")],
    },
  };
  const route = registered[1].route({ thinkingLevel: "max" }, ctx);
  assertEquals(route, { model: model("claude-opus-5-5"), thinkingLevel: "max" });
});
