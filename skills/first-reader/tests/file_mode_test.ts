import assert from "node:assert/strict";
import { test } from "bun:test";
import { join } from "node:path";
import { runScript, tempDir, writeDraft } from "./support.ts";

// Each paragraph is about 100 words in CJK terms, so each one becomes its own passage.
const japanesePassage = (marker: string): string => `${marker}${"あいうえお".repeat(40)}。`;

test("file mode reads a Japanese draft passage by passage", async () => {
  // Arrange
  const dir = await tempDir();
  const draft = await writeDraft(
    dir,
    "draft.md",
    [japanesePassage("第一段落"), japanesePassage("第二段落"), japanesePassage("第三段落")].join("\n\n"),
  );
  const session = join(dir, "session");
  const log = "needle=1 最初の段落は読みやすく、続きが気になりました。";

  // Act
  const start = runScript("feed.ts", ["start", draft, "--session", session, "--persona", "reader"]);
  const next = runScript("feed.ts", ["next", session, "--log", log]);
  const transcript = runScript("feed.ts", ["transcript", session]);
  const status = runScript("feed.ts", ["status", session]);

  // Assert
  assert.equal(start.code, 0);
  assert.match(start.out, /CHUNK 1\/3/);
  assert.match(start.out, /第一段落/);
  assert.equal(next.code, 0);
  assert.match(next.out, /CHUNK 2\/3/);
  assert.match(next.out, /第二段落/);
  assert.doesNotMatch(next.out, /第三段落/);
  assert.equal(transcript.out.split("\n")[1], `[chunk 1] ${log}`);
  assert.equal(status.out.trim(), "persona=reader cursor=2/3 done=False quit_at=None");
}, 20_000);

test("file mode counts the minimum log length in code points", async () => {
  // Arrange: 9 + 15 rocket emoji is 24 code points but 39 UTF-16 units
  const dir = await tempDir();
  const draft = await writeDraft(dir, "draft.md", japanesePassage("第一段落"));
  const session = join(dir, "session");
  runScript("feed.ts", ["start", draft, "--session", session]);
  const shortLog = `needle=1 ${"🚀".repeat(15)}`;

  // Act
  const refused = runScript("feed.ts", ["next", session, "--log", shortLog]);

  // Assert
  assert.equal(refused.code, 1);
  assert.match(refused.err, /^REFUSED: log entry under 25 chars/);
});
