import assert from "node:assert/strict";
import { afterEach, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { paragraph, runScript, tempDir, waitFor, writeDraft } from "./support.ts";

const LONG_LOG = "needle=1 expected more depth, got the next passage and I am still reading";

type Ready = { base: string; admin: string; readers: Record<string, string> };

const servers: Bun.Subprocess[] = [];

afterEach(() => {
  for (const server of servers.splice(0)) server.kill();
});

const startFeed = async (dir: string, draft: string) => {
  const ready = join(dir, "ready.json");
  const proc = Bun.spawn(
    [
      process.execPath,
      join(import.meta.dirname!, "../scripts/feed.ts"),
      "serve",
      draft,
      "--run",
      join(dir, "run"),
      "--readers",
      "keen",
      "--persona",
      "keen=a keen engineer",
      "--port",
      "0",
      "--dwell",
      "0.01",
      "--ready-file",
      ready,
    ],
    { stdout: "ignore", stderr: "pipe" },
  );
  servers.push(proc);
  await waitFor(ready);
  const info = JSON.parse(readFileSync(ready, "utf8")) as Ready;
  return { proc, info, reader: info.readers.keen ?? "" };
};

const draftWithThreePassages = async (dir: string) =>
  writeDraft(
    dir,
    "draft.md",
    [paragraph("PASSAGEONE"), paragraph("PASSAGETWO"), paragraph("PASSAGETHREE")].join("\n\n"),
  );

test("served feed releases one passage at a time and refuses fast or short logs", async () => {
  // Arrange
  const dir = await tempDir();
  const { proc, info, reader } = await startFeed(dir, await draftWithThreePassages(dir));

  // Act
  const start = runScript("feed.ts", ["start"], reader);
  const short = runScript("feed.ts", ["next", "--log", "too short"], reader);
  const fast = runScript("feed.ts", ["next", "--log", LONG_LOG], reader);
  await Bun.sleep(2100);
  const second = runScript("feed.ts", ["next", "--log", LONG_LOG], reader);
  const close = runScript("feed.ts", ["close", "--admin", info.admin]);
  const exitCode = await proc.exited;

  // Assert
  assert.equal(start.code, 0);
  assert.match(start.out, /PASSAGEONE/);
  assert.doesNotMatch(start.out, /PASSAGETWO|PASSAGETHREE/);
  assert.match(short.err, /^REFUSED: log entry under 25 chars/);
  assert.equal(short.code, 1);
  assert.match(fast.err, /^REFUSED: too fast/);
  assert.equal(fast.code, 1);
  assert.equal(second.code, 0);
  assert.match(second.out, /CHUNK 2\/3/);
  assert.match(second.out, /PASSAGETWO/);
  assert.doesNotMatch(second.out, /PASSAGETHREE/);
  assert.equal(JSON.parse(close.out).closed, true);
  assert.equal(exitCode, 0);

  const state = JSON.parse(readFileSync(join(dir, "run/keen/state.json"), "utf8"));
  assert.equal(state.cursor, 1);
  assert.equal(state.done, false);
  assert.equal(state.quit_at, null);
  assert.equal(state.draft, "(served)");
  assert.equal(state.chunks.length, 3);
  assert.equal(readFileSync(join(dir, "run/keen/log.jsonl"), "utf8").split("\n").length - 1, 1);
}, 20_000);

test("quit ends the reader and writes the state with the stop point", async () => {
  // Arrange
  const dir = await tempDir();
  const { proc, info, reader } = await startFeed(dir, await draftWithThreePassages(dir));

  // Act
  runScript("feed.ts", ["start"], reader);
  const quit = runScript("feed.ts", ["quit", "--log", "I stopped here; the claims went vague."], reader);
  runScript("feed.ts", ["close", "--admin", info.admin]);
  await proc.exited;

  // Assert
  assert.equal(quit.code, 0);
  assert.match(quit.out, /^Reader stopped at chunk 1\/3\./);
  const state = JSON.parse(readFileSync(join(dir, "run/keen/state.json"), "utf8"));
  assert.equal(state.quit_at, 1);
  assert.equal(state.done, true);
}, 20_000);
