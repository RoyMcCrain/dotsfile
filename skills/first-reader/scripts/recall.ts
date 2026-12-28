#!/usr/bin/env bun
import { fail, readLog, readState, runMain } from "./lib.ts";

const USAGE = `Build the recall quiz: what survived the reading, tested honestly.

Humans keep gist, not sentences; verbatim memory collapses within seconds
of continued reading. An agent with the draft in context has perfect
verbatim memory, so asking it "what do you remember" is theater. The
honest experiment: hand a FRESH agent only the reading transcript (the
moment log a reader produced during the timed read) and quiz it. What made
it into the log is what registered during reading; what the fresh agent
can reconstruct from the log is the gist that would survive a commute.

Usage: bun scripts/recall.ts <session-dir>
Prints the transcript plus the quiz. Contains no draft text beyond what
the reader chose to quote in their own log, which is exactly the point.
`;

const PREAMBLE =
  "You are answering for a reader who read a piece once, earlier today, " +
  "and no longer has it. Below is the moment-by-moment log they kept " +
  "while reading. You have nothing else. Answer only from this log; " +
  "if the log does not support an answer, say 'nothing survived'.";

const QUIZ = `QUIZ (answer from the log alone):
1. SAYBACK: retell the piece in one sentence, as you'd describe it to a
   colleague. If you can't, say so; that is a finding, not a failure.
2. POINTING: quote any exact words or phrases that stuck. Only what the
   log actually preserved counts.
3. PEAK: the single strongest moment of the read, and why.
4. ENDING: how it ended and how that felt. 'I don't remember the ending'
   is a valid and important answer.
5. CENTER OF GRAVITY: where did the piece feel most alive? Is that the
   same thing the piece claimed to be about?
6. ONE ACTION: is there anything you would now do, check, or tell someone
   because you read this?`;

const main = (argv: string[]): void => {
  if (argv.length !== 1) fail(USAGE);
  const dir = argv[0] ?? "";
  const state = readState(dir);
  const outcome = state.quit_at
    ? `quit at chunk ${state.quit_at} of ${state.chunks.length}`
    : "finished the piece";
  const rule = "-".repeat(60);
  console.log(PREAMBLE);
  console.log(`\npersona: ${state.persona} | ${outcome}`);
  console.log(rule);
  for (const e of readLog(dir)) console.log(`[chunk ${e.chunk}] ${e.quit ? "QUIT " : ""}${e.entry}`);
  console.log(rule);
  console.log(QUIZ);
};

if (import.meta.main) {
  await runMain(() => main(process.argv.slice(2)));
}
