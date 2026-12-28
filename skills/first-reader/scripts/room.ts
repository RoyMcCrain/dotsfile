#!/usr/bin/env bun
/**
 * Build the first-reader page: the draft with the reading still on it.
 *
 * Takes a run directory holding one or more feed.ts sessions and emits a
 * single self-contained HTML page: the draft passage by passage, each
 * reader's margin notes with their needle, quit points rendered as a fold
 * line, a needle strip up top, and lenses. It is a report: the author
 * acts on it by talking to their agent, not by clicking.
 *
 * Usage:
 *   bun scripts/room.ts <run-dir> [--out room.html] [--annotations room-annotations.json]
 *
 * <run-dir> layout: every subdirectory containing state.json + log.jsonl is
 * a reader session. All sessions must come from the same draft.
 *
 * The page builds without annotations, using deterministic fallbacks:
 * excerpts are trimmed from the raw logs, and the memory/trust lenses hide
 * until the annotations file provides their phrase lists. The annotations
 * format is documented in references/room.md; the reviewing agent writes it
 * after the recall and report steps so the page carries curated excerpts, a
 * plain-language verdict, flags, and the lens data.
 */
import { existsSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import {
  cpLen,
  cpSlice,
  DIGIT,
  ExitError,
  fail,
  HEADING_RE,
  isDir,
  type LogRecord,
  parseCommand,
  pyLstrip,
  pyPath,
  pyReplace,
  pySplitlines,
  pyStrip,
  readLog,
  readState,
  readText,
  runMain,
  SPACE,
  type SessionState,
  truthy,
  WORD,
} from "./lib.ts";

const VERSION = "1.0.0";
const M1 = "\ue000";
const M2 = "\ue001";
const P1 = "\ue002";
const P2 = "\ue003";
const E1 = "\ue004";
const E2 = "\ue005";
const N1 = "\ue006";
const N2 = "\ue007";

const MARKER_HTML: [string, string][] = [
  [M1, '<mark class="mem">'],
  [M2, "</mark>"],
  [P1, '<span class="portable">'],
  [P2, "</span>"],
  [E1, '<span class="ent">'],
  [E2, "</span>"],
  [N1, '<span class="num">'],
  [N2, "</span>"],
];

const NEEDLE = new RegExp(`needle${SPACE}*[=:]?${SPACE}*([+-]?[0-9])`, "u");
const LEAD_NEEDLE = new RegExp(`^${SPACE}*needle${SPACE}*[=:]?${SPACE}*[+-]?${DIGIT}[.,;:]?${SPACE}*`, "u");
const SENT_SPLIT = new RegExp(`(?<=[.!?])${SPACE}+`, "u");
const SKIM_WORD = new RegExp(`(?<![${WORD}])skim`, "iu");
const SKIM_NEGATED = /(stop(ped)?|quit|no longer|slowed|without)[^.]{0,20}skimm/iu;
const SENTENCE_END = new RegExp(`[.!?](?:${SPACE}|$)`, "u");
const LIST_ITEM = new RegExp(`^(?:\\*|-|${DIGIT}+\\.)${SPACE}`, "u");
const LIST_STRIP = new RegExp(`^(?:\\*|-|${DIGIT}+\\.)${SPACE}+`, "u");
const PARA_BREAK = new RegExp(`^(?:#{1,6}|\\*|-|${DIGIT}+\\.|\`\`\`)${SPACE}?`, "u");
const NUMBER_WRAP = new RegExp(`(?<![${WORD}-])([${WORD}$][${WORD}.,:%$-]*${DIGIT}[${WORD}.,:%$-]*)`, "gu");
const TAG_SPLIT = /(<[^>]+>)/u;
const BOLD_MD = /\*\*([^\n]+?)\*\*/gu;
const CODE_MD = /`([^`]+)`/gu;
const LINK_MD = /\[([^\]]+)\]\(([^)]+)\)/gu;
const COUNT_WORDS: Partial<Record<number, string>> = {
  1: "One reader",
  2: "Two readers",
  3: "Three readers",
  4: "Four readers",
};
const CHIP_CLASS = new Map<number, string>([
  [2, "n2"],
  [1, "n1"],
  [0, "n0"],
  [-1, "nm1"],
  [-2, "nm2"],
]);
const PALETTE: [string, string][] = [
  ["var(--n1)", "var(--on-n1)"],
  ["var(--ink-soft)", "#fff"],
  ["var(--nm1)", "var(--on-nm1)"],
  ["var(--n2)", "var(--on-n2)"],
];

export type Annotations = {
  title?: string;
  verdict_lead?: string;
  verdict_rest?: string;
  skim?: { commits?: unknown; said?: unknown };
  readers?: Record<string, ReaderMeta>;
  excerpts?: Record<string, Record<string, string>>;
  flags?: Record<string, string>;
  memory_phrases?: string[];
  portable_sentences?: string[];
  entities?: string[];
  opinions?: string[];
  previous?: { summary?: string; run?: string };
};

type Loaded = { dir: string; state: SessionState; entries: LogRecord[] };
type Note = { needle: number; skim: boolean; text: string };
type Sess = Loaded & {
  initial: string;
  label: string;
  title: string;
  key: string;
  quitAt: number | undefined;
  per: Map<number, Note>;
};

const esc = (t: string): string => t.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

const escAttr = (t: string): string => esc(t).replace(/"/g, "&quot;");

const escapeRe = (s: string): string => s.replace(/[\\^$.*+?()[\]{}|/]/gu, (c) => `\\${c}`);

const byLengthDesc = (xs: string[]): string[] => [...xs].sort((a, b) => cpLen(b) - cpLen(a));

const wrapEntity = (seg: string, ph: string): string => {
  const re = new RegExp(`(?<![${WORD}>-])(${escapeRe(ph)})(?![${WORD}])`, "gu");
  return seg.replace(re, (_m, g: string) => `${E1}${g}${E2}`);
};

const wrapNumbers = (seg: string): string => seg.replace(NUMBER_WRAP, (_m, g: string) => `${N1}${g}${N2}`);

// Highlights are inserted as private-use markers, then swapped for HTML after escaping.
class Marker {
  private readonly mem: string[];
  private readonly ents: string[];

  constructor(
    mem: string[],
    private readonly portable: string[],
    ents: string[],
  ) {
    this.mem = byLengthDesc(mem);
    this.ents = byLengthDesc(ents);
  }

  private wrap(seg: string): string {
    let out = seg;
    for (const ph of this.mem) out = pyReplace(out, esc(ph), M1 + esc(ph) + M2);
    for (const ph of this.portable) out = pyReplace(out, esc(ph), P1 + esc(ph) + P2);
    for (const ph of this.ents) out = wrapEntity(out, ph);
    return wrapNumbers(out);
  }

  mark(h: string): string {
    const joined = h
      .split(TAG_SPLIT)
      .map((p) => (p.startsWith("<") ? p : this.wrap(p)))
      .join("");
    return MARKER_HTML.reduce((acc, [from, to]) => pyReplace(acc, from, to), joined);
  }
}

const inlineMd = (t: string): string =>
  esc(t)
    .replace(LINK_MD, "$1")
    .replace(BOLD_MD, "<strong>$1</strong>")
    .replace(CODE_MD, "<code>$1</code>");

const firstSentenceWrap = (phtml: string): string => {
  const m = SENTENCE_END.exec(phtml);
  if (!m) return `<span class="fs">${phtml}</span>`;
  const i = m.index + m[0].length;
  return `<span class="fs">${phtml.slice(0, i)}</span>${phtml.slice(i)}`;
};

type Block = { html: string; next: number };
type ReaderMeta = { initial?: string; label?: string; title?: string };

const codeBlock = (lines: string[], start: number, marker: Marker): Block => {
  const buf: string[] = [];
  let i = start + 1;
  while (i < lines.length && !(lines[i] ?? "").startsWith("```")) {
    buf.push(lines[i] ?? "");
    i += 1;
  }
  return {
    html: `<pre class="code" tabindex="0">${marker.mark(esc(buf.join("\n")))}</pre>`,
    next: i + 1,
  };
};

const headingHtml = (ln: string, marker: Marker): string => {
  const hashes = ln.length - pyLstrip(ln, "#").length;
  const lvl = Math.min(hashes + 1, 4);
  return `<h${lvl}>${marker.mark(inlineMd(pyLstrip(ln, "# ")))}</h${lvl}>`;
};

const listBlock = (lines: string[], start: number, marker: Marker): Block => {
  const items: string[] = [];
  let i = start;
  while (i < lines.length && LIST_ITEM.test(lines[i] ?? "")) {
    const item = (lines[i] ?? "").replace(LIST_STRIP, "");
    items.push(`<li>${firstSentenceWrap(marker.mark(inlineMd(item)))}</li>`);
    i += 1;
  }
  return { html: `<ul>${items.join("")}</ul>`, next: i };
};

const paragraphBlock = (lines: string[], start: number, marker: Marker): Block => {
  const para = [lines[start] ?? ""];
  let i = start + 1;
  while (i < lines.length && pyStrip(lines[i] ?? "") !== "" && !PARA_BREAK.test(lines[i] ?? "")) {
    para.push(lines[i] ?? "");
    i += 1;
  }
  return { html: `<p>${firstSentenceWrap(marker.mark(inlineMd(para.join(" "))))}</p>`, next: i };
};

// The block starting at line i, or undefined for a blank line.
const blockAt = (lines: string[], i: number, marker: Marker): Block | undefined => {
  const ln = lines[i] ?? "";
  if (ln.startsWith("```")) return codeBlock(lines, i, marker);
  if (HEADING_RE.test(ln)) return { html: headingHtml(ln, marker), next: i + 1 };
  if (LIST_ITEM.test(ln)) return listBlock(lines, i, marker);
  if (pyStrip(ln) !== "") return paragraphBlock(lines, i, marker);
  return undefined;
};

const mdBlock = (text: string, marker: Marker): string => {
  const lines = text.split("\n");
  const out: string[] = [];
  let i = 0;
  while (i < lines.length) {
    const block = blockAt(lines, i, marker);
    if (block) {
      out.push(block.html);
      i = block.next;
    } else {
      i += 1;
    }
  }
  return out.join("\n");
};

const parseNeedle = (entry: string): number => {
  const m = NEEDLE.exec(entry);
  if (!m) return 0;
  const value = Number(m[1]);
  return Math.max(-2, Math.min(2, value));
};

const autoExcerpt = (entry: string): string => {
  const t = pyStrip(entry.replace(LEAD_NEEDLE, ""));
  let out = "";
  for (const part of t.split(SENT_SPLIT)) {
    if (out !== "" && cpLen(out) + cpLen(part) > 200) break;
    out = pyStrip(`${out} ${part}`);
    if (cpLen(out) > 140) break;
  }
  return cpSlice(out, 240);
};

const needleMap = (entries: LogRecord[]): Map<number, number> =>
  new Map(entries.map((e) => [e.chunk, parseNeedle(e.entry)]));

const prevStrip = (prevRun: string): string => {
  let previous: Loaded[];
  try {
    previous = loadSessions(prevRun);
  } catch (err) {
    if (err instanceof ExitError) return "";
    throw err;
  }
  const pn = previous[0]?.state.chunks.length ?? 0;
  const maps = previous.map((s) => needleMap(s.entries));
  const cells: string[] = [];
  for (let idx = 1; idx <= pn; idx += 1) {
    const rows = maps.map((m) => {
      const v = m.get(idx);
      return `<i class="tr v${v === undefined ? "x" : v}"></i>`;
    });
    cells.push(
      `<span class="cell" role="img" aria-label="last time, passage ${idx}">${rows.join("")}</span>`,
    );
  }
  return [
    `<div class="scrublabel">last time (${pn} passages)</div>`,
    `<div class="scrub prev" aria-label="how each reader felt last time">${cells.join("")}</div>`,
    '<div class="scrublabel">this time</div>',
  ].join("");
};

const needleChip = (v: number): string => {
  const cls = CHIP_CLASS.get(v) ?? "n0";
  return `<span class="chip ${cls}">${v > 0 ? "+" : ""}${v}</span>`;
};

const signed = (v: number): string => `${v > 0 ? "+" : ""}${v}`;

const renderSkim = (skim: Annotations["skim"]): string => {
  if (!truthy(skim)) return "";
  const tag = truthy(skim?.commits) ? "opened it" : "moved on";
  return `<div class="skim"><div class="flabel">the skimmer ${tag}</div><p>${esc(String(skim?.said ?? ""))}</p></div>`;
};

const renderAskHint = (sessions: Sess[]): string => {
  const names = sessions
    .slice(0, 2)
    .map((s) => `"ask ${esc(s.initial)} ..."`)
    .join(" or ");
  return (
    `<div class="askhint">These are people you can consult. In chat: ${names}, ` +
    '"ask the skimmer what would have made them open it", or "ask everyone ...". ' +
    'Revise in your own editor, then "again" for a fresh read.</div>'
  );
};

const renderStats = (sessions: Sess[], n: number): string => {
  const finished = sessions.filter((s) => s.quitAt === undefined).length;
  const quits = sessions.length - finished;
  const stats = [
    `<span class="statchip"><b>${sessions.length}</b> readers</span>`,
    `<span class="statchip"><b>${finished}</b> finished</span>`,
  ];
  if (quits > 0) {
    stats.push(`<span class="statchip" style="color:var(--nm2-ink)"><b>${quits}</b> stopped early</span>`);
  }
  stats.push(`<span class="statchip"><b>${n}</b> passages</span>`);
  return stats.join("");
};

const renderLegend = (sessions: Sess[], chunkHtml: string[]): string => {
  const countWord = COUNT_WORDS[sessions.length] ?? `${sessions.length} readers`;
  const items = sessions
    .map((s) => `<span class="litem"><span class="who w${s.key}">${esc(s.initial)}</span>${esc(s.title)}</span>`)
    .join("");
  const anySkim = chunkHtml.some((c) => c.includes('class="skimtag"'));
  const skimItem = anySkim
    ? '<span class="litem"><span class="skimtag">skim</span>started skimming here</span>'
    : "";
  return [
    '<div class="legend"><div class="lrow"><span class="flabel">about the margin notes</span> ',
    `${countWord} met this piece one passage at a time, no peeking ahead, and wrote down each `,
    "reaction as it happened. Those raw notes sit beside each passage.</div>",
    `<div class="lrow">${items}</div>`,
    '<div class="lrow"><span class="flabel">each note starts with how it felt</span>',
    '<span class="litem"><span class="chip n2">+2</span>leaning in</span>',
    '<span class="litem"><span class="chip n0">0</span>neutral</span>',
    '<span class="litem"><span class="chip nm2">-2</span>wanted out</span>',
    `${skimItem}</div></div>`,
  ].join("");
};

const lensControls = (ann: Annotations): { buttons: string[]; label: string } => {
  const haveMem = truthy(ann.memory_phrases);
  const haveTrust = truthy(ann.portable_sentences) || truthy(ann.entities);
  const label =
    "see it: as a skimmer" +
    (haveMem ? " · what stuck" : "") +
    (haveTrust ? " · trust signals" : "") +
    " · replay the read";
  const buttons = [
    '<button class="btn" id="lensRead" aria-pressed="true" onclick="lens(\'read\')">reading</button>',
    '<button class="btn" id="lensScan" aria-pressed="false" onclick="lens(\'scan\')">what a skimmer sees</button>',
  ];
  if (haveMem) {
    buttons.push('<button class="btn" id="lensMem" aria-pressed="false" onclick="lens(\'mem\')">what stuck</button>');
  }
  if (haveTrust) {
    buttons.push('<button class="btn" id="lensTrust" aria-pressed="false" onclick="lens(\'trust\')">trust</button>');
  }
  return { buttons, label };
};

const isSessionDir = (path: string): boolean =>
  isDir(path) && existsSync(join(path, "state.json")) && existsSync(join(path, "log.jsonl"));

const loadSessions = (runDir: string): Loaded[] => {
  const sessions: Loaded[] = readdirSync(runDir)
    .sort()
    .filter((name) => isSessionDir(join(runDir, name)))
    .map((name) => {
      const path = join(runDir, name);
      return { dir: name, state: readState(path), entries: readLog(path) };
    });
  if (sessions.length === 0) fail(`No sessions (state.json + log.jsonl) found under ${runDir}`);
  const n = sessions[0]?.state.chunks.length;
  if (sessions.some((s) => s.state.chunks.length !== n)) {
    fail("Sessions disagree on passage count; they must come from one draft.");
  }
  return sessions;
};

const autoExcerptFor = (ann: Annotations, dir: string, e: LogRecord): string =>
  ann.excerpts?.[dir]?.[String(e.chunk)] || autoExcerpt(e.entry);

const notesOf = (ann: Annotations, loaded: Loaded): Map<number, Note> =>
  new Map<number, Note>(
    loaded.entries.map((e) => [
      e.chunk,
      {
        needle: parseNeedle(e.entry),
        skim: SKIM_WORD.test(e.entry) && !SKIM_NEGATED.test(e.entry),
        text: autoExcerptFor(ann, loaded.dir, e),
      },
    ]),
  );

const uniqueInitial = (initial: string, used: Set<string>): string => {
  let value = initial;
  while (used.has(value)) value += "2";
  used.add(value);
  return value;
};

const firstLetter = (persona: string): string => Array.from(persona).slice(0, 1).join("").toUpperCase();

const prepareSessions = (loaded: Loaded[], ann: Annotations): Sess[] => {
  const used = new Set<string>();
  return loaded.map((l, ix) => {
    const meta: ReaderMeta = ann.readers?.[l.dir] ?? {};
    const persona = l.state.persona || l.dir;
    return {
      ...l,
      initial: uniqueInitial(meta.initial || firstLetter(persona), used),
      label: meta.label || persona,
      title: meta.title || persona,
      key: `r${ix}`,
      quitAt: l.state.quit_at ?? undefined,
      per: notesOf(ann, l),
    };
  });
};

const flagMap = (ann: Annotations): Map<number, string> =>
  new Map<number, string>(Object.entries(ann.flags ?? {}).map(([k, v]) => [Number(k), v]));

const skimAttrs = (sessions: Sess[], idx: number): string =>
  sessions
    .filter((s) => s.per.get(idx)?.skim)
    .map((s) => ` data-skim-${s.key}="1"`)
    .join("");

const unseenAttrs = (sessions: Sess[], idx: number): string =>
  sessions
    .filter((s) => s.quitAt !== undefined && idx > s.quitAt)
    .map((s) => ` data-unseen-${s.key}="1"`)
    .join("");

const noteHtml = (s: Sess, idx: number, note: Note): string => {
  const quitHere = s.quitAt === idx;
  const isFinal = s.quitAt === undefined && idx === Math.max(...s.per.keys());
  const tag = note.skim ? '<span class="skimtag">skimmed</span>' : "";
  const head = quitHere ? '<span class="skimtag stop">stopped reading here</span>' : tag;
  const cls = `note note-${s.key}${isFinal || quitHere ? " final" : ""}`;
  return (
    `<div class="${cls}">` +
    `<span class="who w${s.key}" title="${escAttr(s.title)}">${esc(s.initial)}</span>` +
    `${needleChip(note.needle)}${head}<span class="ntext">${esc(note.text)}</span></div>`
  );
};

const notesHtml = (sessions: Sess[], idx: number): string =>
  sessions
    .flatMap((s) => {
      const note = s.per.get(idx);
      return note ? [noteHtml(s, idx, note)] : [];
    })
    .join("");

const foldsHtml = (sessions: Sess[], idx: number): string =>
  sessions
    .filter((s) => s.quitAt === idx)
    .map((s) => `<div class="fold">${esc(s.initial)} stopped here. They never saw anything below this line.</div>`)
    .join("");

const sectionHtml = (idx: number, n: number, body: string, sessions: Sess[], flags: Map<number, string>): string => {
  const flag = flags.has(idx) ? `<div class="flag">${esc(flags.get(idx) ?? "")}</div>` : "";
  return [
    "",
    `  <section class="chunk" id="c${idx}" data-i="${idx}"${skimAttrs(sessions, idx)}${unseenAttrs(sessions, idx)}>`,
    `    <div class="prose">${flag}<div class="cnum">passage ${String(idx).padStart(2, "0")} of ${n}</div>${body}</div>`,
    `    <div class="notes" role="group" aria-label="notes on passage ${idx}">${notesHtml(sessions, idx)}</div>`,
    `  </section>${foldsHtml(sessions, idx)}`,
  ].join("\n");
};

const scrubCell = (idx: number, sessions: Sess[], flags: Map<number, string>): string => {
  const fl = flags.has(idx) ? `<i class="fmark" title="${escAttr(flags.get(idx) ?? "")}"></i>` : "";
  const rows: string[] = [];
  const said: string[] = [];
  for (const s of sessions) {
    const note = s.per.get(idx);
    rows.push(`<i class="tr t${s.key} v${note ? note.needle : "x"}"></i>`);
    said.push(`${s.initial} ${note ? signed(note.needle) : "did not see it"}`);
  }
  const flagPart = flags.has(idx) ? ` (${flags.get(idx)})` : "";
  const label = `passage ${idx}: ${said.join(", ")}${flagPart}`;
  return `<button class="cell" onclick="jump(${idx})" aria-label="${escAttr(label)}">${rows.join("")}${fl}</button>`;
};

const selButtons = (sessions: Sess[]): string =>
  [
    sessions.length > 1
      ? '<button class="btn" id="selall" aria-pressed="true" onclick="sel(\'all\')">both</button>'
      : "",
    ...sessions.map(
      (s) =>
        `<button class="btn" id="sel${s.key}" aria-pressed="false" onclick="sel('${s.key}')">${esc(s.label)}</button>`,
    ),
  ].join("");

const selCss = (sessions: Sess[]): string =>
  sessions
    .map((s) => {
      const k = s.key;
      return [
        `body.sel-${k} .note:not(.note-${k}) { display:none }`,
        `body.sel-${k} .chunk[data-skim-${k}="1"] .prose { opacity:.38 }`,
        `body.sel-${k} .chunk[data-unseen-${k}="1"] .prose { opacity:.12 }`,
        `body.sel-${k} .tr:not(.t${k}) { opacity:.15 }`,
      ].join("\n");
    })
    .join("\n");

const whoCss = (sessions: Sess[]): string =>
  sessions
    .map((s, ix) => {
      const [bg = "", fg = ""] = PALETTE[ix % PALETTE.length] ?? [];
      return `.w${s.key} { background:${bg}; color:${fg} }`;
    })
    .join("\n");

const opinionsHtml = (opinions: string[]): string => {
  if (opinions.length === 0) return "";
  const lis = opinions.map((o) => `<li>${esc(o)}</li>`).join("");
  const plural = opinions.length > 1 ? "s" : "";
  return (
    `<details class="envelope"><summary>I'd push back on ${opinions.length} spot${plural}. ` +
    `Ask me and I'll make the case.</summary><ul>${lis}</ul>` +
    '<p style="font-size:.85rem;color:var(--mute)">These stay opinions; the rewrite stays yours.</p></details>'
  );
};

const readerIntro = (sessions: Sess[]): string =>
  sessions.map((s) => `<span class="who w${s.key}">${esc(s.initial)}</span>${esc(s.title)}.`).join(" ");

const defaultTitle = (chunk0: string): string => {
  const first = pySplitlines(chunk0).find((ln) => HEADING_RE.test(ln));
  const heading = first === undefined ? "" : pyStrip(pyLstrip(first, "# "));
  return heading ? `First read: ${heading}` : "First read of your draft";
};

const previousHtml = (ann: Annotations): string => {
  const summary = ann.previous?.summary ?? "";
  return summary ? `<p class="prev"><b>Since last time:</b> ${esc(summary)}</p>` : "";
};

const previousScrub = (ann: Annotations): string => {
  const prevRun = ann.previous?.run;
  return prevRun && isDir(prevRun) ? prevStrip(prevRun) : "";
};

const pageSubstitutions = (
  ann: Annotations,
  sessions: Sess[],
  chunks: string[],
  chunkHtml: string[],
  flags: Map<number, string>,
): [string, string][] => {
  const n = chunks.length;
  const lens = lensControls(ann);
  const verdictLead = ann.verdict_lead ?? "The readers are done. Their notes are in the margin.";
  const first = chunks[0] ?? "";
  const cells = Array.from({ length: n }, (_, i) => scrubCell(i + 1, sessions, flags));
  return [
    ["@@TITLE@@", esc(ann.title ?? defaultTitle(first))],
    ["@@VERSION@@", VERSION],
    ["@@STATS@@", renderStats(sessions, n)],
    ["@@VERDICT_LEAD@@", esc(verdictLead)],
    ["@@VERDICT_REST@@", esc(ann.verdict_rest ?? "")],
    ["@@PREVIOUS@@", previousHtml(ann)],
    ["@@PREVSCRUB@@", previousScrub(ann)],
    ["@@N@@", String(n)],
    ["@@READER_INTRO@@", readerIntro(sessions)],
    ["@@LEGEND@@", renderLegend(sessions, chunkHtml)],
    ["@@SEL_BTNS@@", selButtons(sessions)],
    ["@@LENS_BTNS@@", lens.buttons.join("")],
    ["@@VIEWS_LABEL@@", lens.label],
    ["@@SEL_CSS@@", selCss(sessions)],
    ["@@WHO_CSS@@", whoCss(sessions)],
    ["@@SCRUB@@", cells.join("")],
    ["@@CHUNKS@@", chunkHtml.join("")],
    ["@@SKIM@@", renderSkim(ann.skim)],
    ["@@ASKHINT@@", renderAskHint(sessions)],
    ["@@OPINIONS@@", opinionsHtml(ann.opinions ?? [])],
  ];
};

const build = (runDir: string, outPath: string, ann: Annotations): void => {
  const sessions = prepareSessions(loadSessions(runDir), ann);
  const chunks = sessions[0]?.state.chunks ?? [];
  const marker = new Marker(ann.memory_phrases ?? [], ann.portable_sentences ?? [], ann.entities ?? []);
  const flags = flagMap(ann);
  const chunkHtml = chunks.map((ch, i) => sectionHtml(i + 1, chunks.length, mdBlock(ch, marker), sessions, flags));
  const tpl = readText(join(import.meta.dir, "room_template.html"));
  const page = pageSubstitutions(ann, sessions, chunks, chunkHtml, flags).reduce(
    (acc, [key, value]) => pyReplace(acc, key, value),
    tpl,
  );
  writeFileSync(outPath, page);
  console.log(`wrote ${outPath} (${cpLen(page)} bytes, ${chunks.length} passages, ${sessions.length} readers)`);
};

const str = (v: string | string[] | undefined): string | undefined => (typeof v === "string" ? v : undefined);

const main = (argv: string[]): void => {
  const { opts, pos } = parseCommand(argv, {
    options: { out: {}, annotations: {} },
    positionals: ["run_dir"],
  });
  const runDir = pyPath(pos[0] ?? "");
  const annPath = pyPath(str(opts.annotations) ?? join(runDir, "room-annotations.json"));
  const ann: Annotations = existsSync(annPath) ? (JSON.parse(readText(annPath)) as Annotations) : {};
  build(runDir, pyPath(str(opts.out) ?? join(runDir, "room.html")), ann);
};

if (import.meta.main) {
  await runMain(() => main(process.argv.slice(2)));
}
