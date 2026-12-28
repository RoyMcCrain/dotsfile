import assert from "node:assert/strict";
import { test } from "bun:test";
import { mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { runScript, tempDir } from "./support.ts";

const writeSession = async (run: string, name: string) => {
  const dir = join(run, name);
  await mkdir(dir, { recursive: true });
  const state = { persona: name, chunks: ["SECRETDRAFT one", "SECRETDRAFT two"], cursor: 1, done: true, quit_at: 2 };
  await writeFile(join(dir, "state.json"), JSON.stringify(state));
  await writeFile(join(dir, "log.jsonl"), `${JSON.stringify({ chunk: 2, quit: true, entry: `note from ${name}` })}\n`);
};

test("ask and recall answer from the reader's own log without the draft", async () => {
  // Arrange
  const run = await tempDir();
  await writeSession(run, "keen");
  await writeSession(run, "skeptic");

  // Act
  const ask = runScript("ask.ts", [run, "keen", "why stop?"]);
  const all = runScript("ask.ts", [run, "all", "why stop?"]);
  const recall = runScript("recall.ts", [join(run, "keen")]);

  // Assert
  for (const result of [ask, recall]) {
    assert.equal(result.code, 0);
    assert.match(result.out, /QUIT note from keen/);
    assert.doesNotMatch(result.out, /SECRETDRAFT|note from skeptic/);
  }
  assert.match(all.out, /note from keen[\s\S]*reader: skeptic[\s\S]*note from skeptic/);
});
