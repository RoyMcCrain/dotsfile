import assert from "node:assert/strict";
import { test } from "bun:test";
import { runScript, tempDir, writeDraft } from "./support.ts";

const DRAFT = [
  "# Launch notes",
  "We measured 4,100 users in 2024. I was wrong about the cache, and it cost us 3 days.",
  "- Latency fell to 90ms\n- Cost was $3M",
].join("\n\n");

test("skim shows the scanner view with numbers, headings and list lines", async () => {
  // Arrange
  const draft = await writeDraft(await tempDir(), "draft.md", DRAFT);

  // Act
  const result = runScript("skim.ts", [draft]);

  // Assert
  assert.equal(result.code, 0);
  assert.match(result.out, /stats: 30 words \| ~1 min full read \| ~1 phone screens/);
  assert.match(result.out, /fixation tokens: numbers=\['4,100', '2024', '3', '\$3M'\]/);
  assert.match(result.out, /^# Launch notes$/m);
  assert.match(result.out, /^We measured 4,100 users in 2024\.$/m);
  assert.match(result.out, /^  Cost was \$3M$/m);
});

test("signals --json measures the small draft", async () => {
  // Arrange
  const draft = await writeDraft(await tempDir(), "draft.md", DRAFT);

  // Act
  const result = runScript("signals.ts", [draft, "--json"]);
  const measured = JSON.parse(result.out);

  // Assert
  assert.equal(result.code, 0);
  assert.equal(measured.words, 27);
  assert.equal(measured.sentences, 3);
  assert.equal(measured.sentence_len.mean, 9);
  assert.match(result.out, /"mean": 9,/);
  assert.equal(measured.sentence_len.sd, 2.4);
  assert.equal(measured.costly.numbers.count, 3);
  assert.deepEqual(measured.costly.numbers.sample, ["4,100", "2024.", "90ms"]);
  assert.equal(measured.costly.admissions_against_interest.count, 1);
  assert.equal(measured.costly.first_person_sentences, 1);
  assert.equal(measured.type_token_ratio, 0.917);
});
