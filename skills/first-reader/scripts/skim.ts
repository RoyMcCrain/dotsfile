#!/usr/bin/env bun
import {
  cpLen,
  cpSlice,
  DIGIT,
  fail,
  HEADING_RE,
  paragraphsOf,
  pyListRepr,
  pyLstrip,
  pySplit,
  pySplitlines,
  readText,
  runMain,
  SPACE,
  WORD,
} from "./lib.ts";

const USAGE = `Produce the scanner's view of a draft: what a skimming reader actually
fixates on, and nothing else.

Eyetracking work (Nielsen Norman Group) shows scanners fixate on headings,
the first words of lines and paragraphs, bold spans, numbers, and links,
and skip nearly everything else. This prints exactly that view so a fresh
reader agent can answer the only question a scanner answers: what is this,
and do I commit? Feeding the full text would break the experiment, so this
script deliberately truncates.

Usage: bun scripts/skim.ts <draft.md|draft.txt>
`;

const WPM = 238; // average adult silent reading speed (Brysbaert 2019 meta-analysis)
const MOBILE_CHARS_PER_LINE = 38;
const MOBILE_LINES_PER_SCREEN = 14;
const FIRST_WORDS = 9;

const BOLD = new RegExp("\\*\\*([^\\n]+?)\\*\\*|__([^\\n]+?)__", "gu");
const LINKS = /\[([^\]]+)\]\(/gu;
const NUMBERS = new RegExp(
  `(?<![${WORD}./-])(?:\\$[${DIGIT},.]+[kKmMbB]?|${DIGIT}+(?:[.,]${DIGIT}+)*%?|${DIGIT}{4})(?![${WORD}/-])`,
  "gu",
);
const FIRST_SENTENCE = new RegExp(`^[\\s\\S]+?[.!?](?=${SPACE}|$)`, "u");
const LIST_PREFIXES = ["- ", "* ", "1.", "> "];

const firstSentence = (p: string): string => {
  const m = FIRST_SENTENCE.exec(p);
  return (m ? m[0] : p).replace(/\n/g, " ");
};

const firstWords = (p: string, n = FIRST_WORDS): string => {
  const words = pySplit(p.replace(/\n/g, " "));
  if (words.length <= n) return words.join(" ");
  return `${words.slice(0, n).join(" ")} ...`;
};

const boldSpans = (text: string): string[] =>
  [...text.matchAll(BOLD)].map((m) => m[1] || m[2] || "");

const bodyLine = (p: string, bodyCount: number): string =>
  bodyCount <= 2 ? firstSentence(p) : firstWords(p);

// Each paragraph becomes one line of the scanner's view.
const scannerLines = (paragraphs: string[]): string[] => {
  const lines: string[] = [];
  let bodyCount = 0;
  for (const p of paragraphs) {
    if (HEADING_RE.test(p)) {
      lines.push(pySplitlines(p)[0] ?? "");
      continue;
    }
    if (LIST_PREFIXES.some((prefix) => p.startsWith(prefix))) {
      for (const line of pySplitlines(p).slice(0, 6)) {
        lines.push(`  ${firstWords(pyLstrip(line, "->*1234567890. "))}`);
      }
      continue;
    }
    bodyCount += 1;
    lines.push(bodyLine(p, bodyCount));
  }
  return lines;
};

const main = (argv: string[]): void => {
  if (argv.length !== 1) fail(USAGE);
  const text = readText(argv[0] ?? "");
  const paragraphs = paragraphsOf(text);
  const words = pySplit(text).length;
  const bold = boldSpans(text);
  const links = [...text.matchAll(LINKS)].map((m) => m[1] ?? "");
  const numbers = [...text.matchAll(NUMBERS)].map((m) => m[0]);
  const screens = Math.max(1, Math.round(cpLen(text) / (MOBILE_CHARS_PER_LINE * MOBILE_LINES_PER_SCREEN)));

  console.log("SCANNER VIEW (what a skimming reader fixates on; the full text is withheld)");
  console.log(
    `stats: ${words} words | ~${Math.max(1, Math.round(words / WPM))} min full read | ~${screens} phone screens`,
  );
  console.log(
    `fixation tokens: numbers=${numbers.length > 0 ? pyListRepr(numbers.slice(0, 20)) : "NONE"}`,
  );
  if (bold.length > 0) console.log(`bold spans: ${pyListRepr(bold.slice(0, 12).map((b) => cpSlice(b, 60)))}`);
  if (links.length > 0) console.log(`link texts: ${pyListRepr(links.slice(0, 12))}`);
  console.log("-".repeat(60));
  for (const line of scannerLines(paragraphs)) console.log(line);
  console.log("-".repeat(60));
  console.log(
    "Question for the reader: from this view alone, say (1) what you think this piece is and what it will argue, " +
      "(2) whether your cast persona commits to a full read or moves on, and (3) the single element above " +
      "that decided it.",
  );
};

if (import.meta.main) {
  await runMain(() => main(process.argv.slice(2)));
}
