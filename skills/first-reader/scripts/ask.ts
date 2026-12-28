#!/usr/bin/env bun
import { existsSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { fail, pyStrip, readLog, readState, readText, runMain } from "./lib.ts";

const USAGE = `Consult a reader after the run: they answer in character, from their own log.

A real beta reader can be asked follow-ups: "what would have convinced
you?", "where exactly did you check out?", "did you notice the retention
example?" This script packages one reader's persona and moment-by-moment
log with the author's question so a fresh agent can answer AS that reader,
grounded in what actually happened to them during the read, and nothing
else. The draft is never included: like a person the next day, the reader
has their memory of the experience, not the text.

Usage:
  bun scripts/ask.ts <run-dir> <reader> "<question>"     one reader (session dir name)
  bun scripts/ask.ts <run-dir> skim "<question>"         the skim-gate reader
  bun scripts/ask.ts <run-dir> all "<question>"          every reader, one bundle each

Hand each printed bundle to a fresh subagent and relay its answer in the
reader's voice. Readers stay honest: an answer the log cannot support is
"I can't say; I didn't note it at the time."
`;

const skimBundle = (run: string, question: string): string | undefined => {
  const note = join(run, "skim.txt");
  if (!existsSync(note)) return undefined;
  return (
    "You are the reader who skimmed this piece and decided whether to open it. You saw only the " +
    "scanner's view (headings, first lines, numbers, links), never the full text, and you still have not " +
    `read it. This is what you said at the time:\n\n${pyStrip(readText(note))}\n\n` +
    `The author asks you: ${question}\n\nAnswer in your own voice, in under 120 words, from that decision ` +
    "and nothing else. If you would need to have read the piece to answer, say so."
  );
};

const readerBundle = (dir: string, question: string): string | undefined => {
  if (!existsSync(join(dir, "state.json"))) return undefined;
  const state = readState(dir);
  const log = readLog(dir)
    .map((e) => `[passage ${e.chunk}] ${e.quit ? "QUIT " : ""}${e.entry}`)
    .join("\n");
  const how = state.quit_at
    ? `stopped at passage ${state.quit_at} of ${state.chunks.length}`
    : `finished all ${state.chunks.length} passages`;
  return (
    `You are ${state.persona}. Earlier today you read a piece one passage at a time and ${how}. ` +
    "You no longer have the text; you have your memory of reading it, which is exactly the notes you kept " +
    `as you went:\n\n${log}\n\nThe author asks you: ${question}\n\n` +
    "Answer as yourself, in under 150 words, grounded only in what you noted at the time. Quote your own " +
    "notes where they answer it. Do not invent details of the text you did not note. If the log does not " +
    "support an answer, say 'I can't say; I didn't note it at the time.' Never suggest rewrites; say what " +
    "happened to you and what would have had to be true for it to go differently."
  );
};

const bundle = (run: string, name: string, question: string): string | undefined =>
  name === "skim" ? skimBundle(run, question) : readerBundle(join(run, name), question);

const readerNames = (run: string): string[] => {
  const names = readdirSync(run)
    .filter((n) => existsSync(join(run, n, "state.json")))
    .sort();
  if (existsSync(join(run, "skim.txt"))) names.push("skim");
  return names;
};

const main = (argv: string[]): void => {
  if (argv.length !== 3) fail(USAGE);
  const [run = "", who = "", question = ""] = argv;
  const names = who === "all" ? readerNames(run) : [who];
  const sections = names.map((name) => {
    const text = bundle(run, name, question);
    if (text === undefined) fail(`no reader '${name}' under ${run}`);
    return `===== reader: ${name} =====\n${text}`;
  });
  console.log(sections.join("\n\n"));
};

if (import.meta.main) {
  await runMain(() => main(process.argv.slice(2)));
}
