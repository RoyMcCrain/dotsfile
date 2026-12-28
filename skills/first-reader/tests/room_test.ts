import assert from "node:assert/strict";
import { test } from "bun:test";
import { mkdir, writeFile } from "node:fs/promises";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { runScript, tempDir } from "./support.ts";

const writeSession = async (run: string, name: string, state: object, entries: object[]) => {
  const dir = join(run, name);
  await mkdir(dir, { recursive: true });
  await writeFile(join(dir, "state.json"), JSON.stringify(state));
  await writeFile(join(dir, "log.jsonl"), entries.map((e) => JSON.stringify(e)).join("\n") + "\n");
};

test("room page keeps $& and $1 literally and escapes HTML", async () => {
  // Arrange
  const dir = await tempDir();
  const run = join(dir, "run");
  const chunks = ["# Title\n\nCost was $& and <b>bold</b> here.", "Second $1 paragraph."];
  await writeSession(
    run,
    "keen",
    { draft: "(served)", persona: "keen", chunks, cursor: 1, done: true, quit_at: null, started: 1 },
    [
      { chunk: 1, quit: false, entry: "needle=1 the $& and <i>tags</i> were fine here.", t: 1 },
      { chunk: 2, quit: false, entry: "needle=2 $1 read well and I finished the piece.", t: 2 },
    ],
  );
  const annotations = join(dir, "annotations.json");
  await writeFile(annotations, JSON.stringify({ title: "Read $& now", flags: { 1: 'x" onmouseover="alert(1)' } }));
  const out = join(dir, "room.html");

  // Act
  const result = runScript("room.ts", [run, "--annotations", annotations, "--out", out]);

  // Assert
  assert.equal(result.code, 0);
  const html = readFileSync(out, "utf8");
  assert.match(html, /Cost was \$&amp; and &lt;b&gt;bold&lt;\/b&gt; here\./);
  assert.match(html, /Second <span class="num">\$1<\/span> paragraph\./);
  assert.doesNotMatch(html, /<b>bold<\/b>/);
  assert.doesNotMatch(html, /<i>tags<\/i>/);
  assert.doesNotMatch(html, /title="x" onmouseover=/);
  assert.match(html, /<title>Read \$&amp; now<\/title>/);
  assert.match(result.out, /^wrote .*room\.html \(\d+ bytes, 2 passages, 1 readers\)/);
});
