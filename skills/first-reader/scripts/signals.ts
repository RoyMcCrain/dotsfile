#!/usr/bin/env bun
import {
  DIGIT,
  fail,
  roundTo,
  pySplit,
  pyStrip,
  readText,
  runMain,
  SPACE,
  WORD,
} from "./lib.ts";

const USAGE = `Measure the trust signals a draft pays, and what they cost the writer.

Readers judge credibility by costly signals: details that could be checked,
numbers that could be wrong, commitments that expose the writer. Free
signals (generic praise, safe hedges, uniform confidence) are worthless
precisely because they cost nothing. The accurate human detectors of AI
text (Russell et al. 2025) key on this layer, not on banned words.

These are measurements, not verdicts. A poem scores zero specifics and is
not worse for it; a launch post scoring zero specifics is a finding. The
skill decides what a number means for this genre; this script only counts.

Usage: bun scripts/signals.ts <draft> [--json]
`;

// Python's \b, expressed with lookarounds: a word boundary before a word-character alternation.
const word = (alternation: string, flags: string): RegExp =>
  new RegExp(`(?<![${WORD}])(?:${alternation})(?![${WORD}])`, flags);

const HEDGES = word(
  "might|may|could|perhaps|possibly|arguably|potentially|seems?|somewhat|likely|probably|tend(?:s)? to|in some cases|to some extent|it could be argued",
  "iu",
);
const CERTAINTY = word(
  "definitely|certainly|always|never|must|undeniably|clearly|obviously|of course|without a doubt",
  "iu",
);
const FIRST_PERSON = word("I|I'm|I've|I'd|my|me|we|our", "u");
const ADMISSION = word(
  "I was wrong|we were wrong|I don't know|I'm not sure|didn't work|failed|my mistake|I missed|we missed|turned out I|I had to throw|embarrassing|uncomfortable|I still can't|was a fantasy|took us [^\\n]{0,20} to notice|we broke|our fault",
  "iu",
);
const FENCED = /```[\s\S]*?```/gu;
const HEADING_LINE = new RegExp(`(?<![^\\n])#{1,6}${SPACE}[^\\n]*(?=\\n|$)`, "gu");
const SENTENCE_SPLIT = new RegExp(`(?<=[.!?])${SPACE}+`, "u");
// any token carrying a digit: 4,100, $3M, 90-second, v2.3, 48MB, 2:47am
const NUMBER_TOKEN = new RegExp(
  `(?:(?<![${WORD}])(?=[${WORD}])|(?<=[${WORD}])(?=\\$))[${WORD}$][${WORD}.,:%$-]*${DIGIT}[${WORD}.,:%$-]*`,
  "gu",
);
const QUOTES = /["“]([^"”]{10,200})["”]/gu;
const PROPER = new RegExp(
  `(?<![.!?]${SPACE})(?<!^)(?<!\\n)(?<![${WORD}])([A-Z][a-zA-Z]+(?:${SPACE}[A-Z][a-zA-Z]+)*)(?![${WORD}])`,
  "gu",
);
const NOT_NOUNS = new Set(["I", "The", "A", "An", "But", "And", "It", "This", "That", "If", "So"]);
const DIGIT_RE = new RegExp(`${DIGIT}`, "u");

const clean = (text: string): string => {
  const unfenced = text.replace(FENCED, " ");
  return unfenced.replace(HEADING_LINE, " ");
};

const sentences = (text: string): string[] =>
  clean(text)
    .replace(/\n/g, " ")
    .split(SENTENCE_SPLIT)
    .map((s) => pyStrip(s))
    .filter((s) => pySplit(s).length >= 3);

const properNouns = (text: string): string[] =>
  [...text.matchAll(PROPER)].map((m) => m[1] ?? "").filter((h) => !NOT_NOUNS.has(h));

const numberTokens = (text: string): string[] => [...clean(text).matchAll(NUMBER_TOKEN)].map((m) => m[0]);

const isPortable = (s: string, nouns: string[]): boolean =>
  !DIGIT_RE.test(s) && !FIRST_PERSON.test(s) && !nouns.some((n) => s.includes(n));

// Population standard deviation from integer sums, so exact roots match Python's statistics.pstdev.
const stdev = (xs: number[]): number => {
  const n = xs.length;
  const sum = xs.reduce((a, b) => a + b, 0);
  const sumSq = xs.reduce((a, b) => a + b * b, 0);
  return Math.sqrt(n * sumSq - sum * sum) / n;
};

const sentenceLengths = (lens: number[]): Record<string, unknown> => {
  const total = lens.reduce((a, b) => a + b, 0);
  const meanRaw = total / lens.length;
  const sd = stdev(lens);
  return {
    mean: roundTo(meanRaw, 1),
    sd: roundTo(sd, 1),
    burstiness: roundTo(sd / Math.max(meanRaw, 1), 2),
    max: Math.max(...lens),
    min: Math.min(...lens),
  };
};

const share = (count: number, total: number) => roundTo(count / total, 2);

const sampleOf = <T>(items: T[], n: number): T[] => items.slice(0, n);

const measure = (text: string): Record<string, unknown> => {
  const sents = sentences(text);
  if (sents.length === 0) fail("No prose sentences found.");
  const lens = sents.map((s) => pySplit(s).length);
  const words = lens.reduce((a, b) => a + b, 0);
  const per100 = (n: number) => roundTo((n * 100) / Math.max(words, 1), 2);
  const numbers = numberTokens(text);
  const quotes = [...text.matchAll(QUOTES)].length;
  const hedged = sents.filter((s) => HEDGES.test(s));
  const certain = sents.filter((s) => CERTAINTY.test(s));
  const admissions = sents.filter((s) => ADMISSION.test(s));
  const nouns = properNouns(clean(text));
  const tokens = text.toLowerCase().match(/[a-zA-Z']+/g) ?? [];
  const portable = sents.filter((s) => isPortable(s, nouns));
  const marked = new Set([...hedged, ...certain]).size;

  return {
    words,
    sentences: sents.length,
    sentence_len: sentenceLengths(lens),
    costly: {
      numbers: { count: numbers.length, per100w: per100(numbers.length), sample: sampleOf(numbers, 10) },
      named_entities: {
        count: nouns.length,
        per100w: per100(nouns.length),
        sample: sampleOf([...new Set(nouns)], 10),
      },
      direct_quotes: quotes,
      admissions_against_interest: { count: admissions.length, sample: sampleOf(admissions, 3) },
      first_person_sentences: sents.filter((s) => FIRST_PERSON.test(s)).length,
    },
    free: {
      hedged_sentences: { count: hedged.length, share: share(hedged.length, sents.length), sample: sampleOf(hedged, 3) },
      certainty_sentences: { count: certain.length, share: share(certain.length, sents.length) },
      epistemically_marked_share: share(marked, sents.length),
    },
    portable_sentences: {
      count: portable.length,
      share: share(portable.length, sents.length),
      sample: sampleOf(portable, 5),
    },
    type_token_ratio: roundTo(new Set(tokens).size / Math.max(tokens.length, 1), 3),
  };
};

const READING_NOTES =
  "\nReading notes: costly signals expose the writer and buy trust; " +
  "portable sentences fit any document and buy nothing. A piece where " +
  "most sentences are portable and unmarked is committing to nothing.";

const main = (argv: string[]): void => {
  const asJson = argv.includes("--json");
  const paths = argv.filter((a) => a !== "--json");
  if (paths.length !== 1) fail(USAGE);
  const result = measure(readText(paths[0] ?? ""));
  if (asJson) {
    console.log(JSON.stringify(result, undefined, 2));
    return;
  }
  console.log("TRUST SIGNAL MEASUREMENTS (counts, not verdicts; genre decides meaning)");
  console.log(JSON.stringify(result, undefined, 2));
  console.log(READING_NOTES);
};

if (import.meta.main) {
  await runMain(() => main(process.argv.slice(2)));
}
