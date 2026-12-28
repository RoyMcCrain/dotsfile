#!/usr/bin/env bun
/**
 * Reveal a draft to a reader one passage at a time, with no lookahead.
 *
 * Modified by the explainer project (2026-09): word counts treat CJK text as
 * about one word per two characters, and sentences also end at 。！？, so
 * Japanese drafts are served in paragraph-sized beats and paced like English.
 * Upstream: https://github.com/Shubhamsaboo/awesome-llm-apps/tree/main/agent_skills/first-reader
 * Ported from Python to TypeScript on Bun in this copy (see UPSTREAM.md).
 *
 * Humans read forward in time: at any sentence they know what came before,
 * roughly how much text remains, and nothing else. An LLM sees the whole
 * document at once, which makes "read this like a human" performed rather
 * than real. This driver restores the arrow of time, and in served mode it
 * enforces it: the text lives only in the memory of a local server the
 * orchestrator starts; each reader gets a one-line address with a token
 * and never a path; the server releases the next passage only after the
 * reader logs what just happened in them, never re-serves anything but the
 * current passage, and refuses to move faster than a person could read.
 * Nothing about the piece is written where a reader could find it until
 * every reader is finished.
 *
 * SERVED MODE (default whenever readers are separate agents)
 *
 *   Orchestrator, in the background:
 *     bun scripts/feed.ts serve <draft> --run <run-dir> --readers keen,skeptic
 *   It prints one READER_FEED address per reader plus an admin address.
 *   Hand each reader ONLY its own address, e.g.
 *     export READER_FEED=http://127.0.0.1:PORT/<token>
 *
 *   Reader (READER_FEED set in its shell):
 *     bun scripts/feed.ts start
 *     bun scripts/feed.ts next --log "needle=<-2..+2> expected... got... <felt notes>"
 *     bun scripts/feed.ts quit --log "needle=-2 <why the persona stopped>"
 *
 *   Orchestrator, to watch and to finish:
 *     bun scripts/feed.ts progress --admin <admin-address>
 *     bun scripts/feed.ts close --admin <admin-address>
 *   Closing writes <run-dir>/<reader>/state.json + log.jsonl in the layout
 *   recall.ts and room.ts expect. Logs stream to log.jsonl live (they hold
 *   only the reader's own words). The server also closes itself once every
 *   reader has finished or quit.
 *
 * FILE MODE (solo fallback: one mind plays reader and reviewer)
 *
 *     bun scripts/feed.ts start <draft> --session <dir> [--persona <name>]
 *     bun scripts/feed.ts next <dir> --log "<entry>"
 *     bun scripts/feed.ts quit <dir> --log "<entry>"
 *     bun scripts/feed.ts transcript <dir>
 *     bun scripts/feed.ts status <dir>
 *
 * Log entry format (one line, free text, but include):
 *   needle=<-2..+2>  the felt reaction right now, minus is boredom/distrust
 *   expect: what you now expect next     got: what this chunk actually was
 *   plus anything felt: skimmed, lost, won back, doubted a claim, laughed.
 */
import { randomBytes } from "node:crypto";
import { appendFileSync, mkdirSync, writeFileSync } from "node:fs";
import * as http from "node:http";
import { join } from "node:path";
import {
  type CliSpec,
  cpLen,
  fail,
  floatOption,
  HEADING_RE,
  intOption,
  type LogRecord,
  type Parsed,
  parseCommand,
  paragraphsOf,
  pyRepr,
  pySplit,
  pyStrip,
  readLog,
  readState,
  readText,
  runMain,
  type SessionState,
  SPACE,
  usageError,
  writeState,
} from "./lib.ts";

const TARGET_WORDS = 85; // a paragraph-scale beat
const MAX_WORDS = 200; // split anything longer: nobody swallows 200 words as one beat
const MIN_LOG_CHARS = 25;
const SHORT_LOG = `log entry under ${MIN_LOG_CHARS} chars. What happened in you during that chunk? needle=?, expected what, got what?`;
const BRIEFING =
  "You are this persona encountering this text cold. React honestly; " +
  "your persona's patience budget is real, and quitting is a finding, " +
  "not a failure.";
const FEED_TIMEOUT_MS = 30_000;
const WATCH_INTERVAL_MS = 5_000;
const QUIET_AFTER_CLOSE_S = 90;

const CJK = /[\u3040-\u30ff\u3400-\u9fff\uf900-\ufaff\uff66-\uff9f]/gu;
const SENTENCE = new RegExp(`.+?(?:[.!?](?=${SPACE}|$)|[。！？]|$)`, "gsu");

// Space-separated words, plus about one word per two CJK characters.
export const nwords = (text: string): number => {
  const cjk = text.match(CJK)?.length ?? 0;
  return pySplit(text.replace(CJK, " ")).length + Math.floor((cjk + 1) / 2);
};

const sentencesOf = (paragraph: string): string[] => paragraph.match(SENTENCE) ?? [];

// Split a paragraph over MAX_WORDS at sentence ends; a sentence-less blob still gets beats.
const splitLong = (paragraph: string): string[] => {
  const out: string[] = [];
  let piece: string[] = [];
  let count = 0;
  for (const sentence of sentencesOf(paragraph)) {
    let words = pySplit(sentence);
    while (words.length > MAX_WORDS) {
      out.push([...piece, ...words.slice(0, TARGET_WORDS)].join(" "));
      piece = [];
      count = 0;
      words = words.slice(TARGET_WORDS);
    }
    const joined = words.join(" ");
    piece.push(joined);
    count += nwords(joined);
    if (count >= TARGET_WORDS) {
      out.push(piece.join(" "));
      piece = [];
      count = 0;
    }
  }
  if (piece.length > 0) out.push(piece.join(" "));
  return out;
};

type Pending = { parts: string[]; words: number };

const noPending = (): Pending => ({ parts: [], words: 0 });
const joinPending = (b: Pending): string => b.parts.join("\n\n");

// Short paragraphs pool into a beat of about TARGET_WORDS; long ones are split on their own.
const addParagraph = (out: string[], pending: Pending, p: string): Pending => {
  const w = nwords(p);
  if (w > MAX_WORDS) {
    if (pending.parts.length > 0) out.push(joinPending(pending));
    for (const piece of splitLong(p)) out.push(piece);
    return noPending();
  }
  // a heading stays attached to the paragraph that follows it
  const heading = HEADING_RE.test(p) && pending.words === 0;
  const words = heading ? 0 : pending.words + w;
  const parts = [...pending.parts, p];
  if (!heading && words >= TARGET_WORDS) {
    out.push(joinPending({ parts, words }));
    return noPending();
  }
  return { parts, words };
};

export const chunk = (text: string): string[] => {
  const out: string[] = [];
  const last = paragraphsOf(text).reduce((pending, p) => addParagraph(out, pending, p), noPending());
  if (last.parts.length > 0) out.push(joinPending(last));
  return out;
};

export const chunkHeader = (i: number, chunks: string[]): string => {
  const remaining = chunks.slice(i + 1).reduce((sum, c) => sum + nwords(c), 0);
  return `--- CHUNK ${i + 1}/${chunks.length} (${remaining} words remain after this) ---`;
};

const chunkFooter = (): string =>
  '--- record your moment log with: feed.ts next --log "..." ' +
  '(or feed.ts quit --log "..." if your persona stops here) ---';

// A person needs roughly words/4 seconds at 238 wpm; the floor is a fraction of that.
const dwellFloor = (text: string, factor: number): number =>
  factor > 0 ? Math.max(2, nwords(text) * factor) : 0;

const now = (): number => Date.now() / 1000;
const token = (): string => randomBytes(18).toString("base64url");

type Reader = {
  name: string;
  persona: string;
  cursor: number;
  done: boolean;
  started?: number;
  servedAt?: number;
  quitAt?: number;
};

type Reply = {
  refused?: string;
  error?: string;
  briefing?: string;
  end?: string;
  header?: string;
  text?: string;
  footer?: string;
};

type Body = Record<string, unknown>;
type Routed = { status: number; body: unknown; stopAfter?: boolean };

const NOT_FOUND: Routed = { status: 404, body: { error: "not found" } };
const ok = (body: unknown): Routed => ({ status: 200, body });

// Served mode: state lives in memory until every reader finishes or close is called.
class Feed {
  readonly chunks: string[];
  readonly words: number;
  readonly admin = token();
  readonly readers = new Map<string, Reader>();
  closed = false;

  constructor(
    draft: string,
    private readonly runDir: string,
    names: string[],
    personas: Map<string, string>,
    private readonly dwell: number,
  ) {
    const text = readText(draft);
    this.chunks = chunk(text);
    this.words = nwords(text);
    for (const name of names) {
      const dir = join(runDir, name);
      mkdirSync(dir, { recursive: true });
      writeFileSync(join(dir, "log.jsonl"), "");
      this.readers.set(token(), { name, persona: personas.get(name) ?? name, cursor: 0, done: false });
    }
  }

  lastServed(): number {
    return Math.max(0, ...[...this.readers.values()].map((r) => r.servedAt ?? 0));
  }

  anyStarted(): boolean {
    return [...this.readers.values()].some((r) => r.started !== undefined);
  }

  private payload(r: Reader): Reply & { index: number; total: number } {
    r.servedAt = now();
    return {
      header: chunkHeader(r.cursor, this.chunks),
      text: this.chunks[r.cursor],
      footer: chunkFooter(),
      index: r.cursor + 1,
      total: this.chunks.length,
    };
  }

  start(r: Reader): Reply {
    if (r.done) return { error: "Session already finished." };
    const first = r.started === undefined;
    if (r.started === undefined) r.started = now();
    const briefing = first
      ? `SESSION ${r.name} | persona: ${r.persona} | ${this.chunks.length} chunks, ${this.words} words total\n${BRIEFING}`
      : "(re-showing the current passage; nothing advanced)";
    return { ...this.payload(r), briefing };
  }

  private dwellRefusal(r: Reader): Reply | undefined {
    if (r.servedAt === undefined || this.dwell <= 0) return undefined;
    const floor = dwellFloor(this.chunks[r.cursor] ?? "", this.dwell);
    const waited = now() - r.servedAt;
    if (waited >= floor) return undefined;
    return {
      refused:
        `too fast: a person needs about ${Math.round(floor)}s with this passage ` +
        `and ${Math.round(waited)}s have passed. Read it, then log what happened.`,
    };
  }

  // The dwell floor guards lookahead; quitting reveals nothing, so a reader may leave at once.
  private record(r: Reader, entry: unknown, quit: boolean, checkDwell: boolean, chunkNo?: number): Reply | undefined {
    const text = typeof entry === "string" ? pyStrip(entry) : "";
    if (cpLen(text) < MIN_LOG_CHARS) return { refused: SHORT_LOG };
    const tooFast = checkDwell ? this.dwellRefusal(r) : undefined;
    if (tooFast) return tooFast;
    const rec: LogRecord = { chunk: chunkNo ?? r.cursor + 1, quit, entry: text, t: now() };
    appendFileSync(join(this.runDir, r.name, "log.jsonl"), `${JSON.stringify(rec)}\n`);
    return undefined;
  }

  next(r: Reader, entry: unknown): Reply {
    if (r.done) return { error: "Session already finished." };
    if (r.started === undefined) return { error: "Call feed.ts start first." };
    const bad = this.record(r, entry, false, true);
    if (bad) return bad;
    r.cursor += 1;
    if (r.cursor >= this.chunks.length) {
      r.done = true;
      this.maybeFinish();
      return {
        end:
          "END OF PIECE. The reader finished. Add one final log line for the " +
          'ending itself via: feed.ts quit --log "final: ..."',
      };
    }
    return this.payload(r);
  }

  quit(r: Reader, entry: unknown): Reply {
    if (r.started === undefined) return { error: "Call feed.ts start first." };
    const finished = r.done || r.cursor >= this.chunks.length - 1;
    // a final reaction after END belongs to the last chunk, not cursor+1
    const bad = this.record(r, entry, !finished, false, r.done ? this.chunks.length : undefined);
    if (bad) return bad;
    r.done = true;
    r.quitAt = finished ? undefined : r.cursor + 1;
    r.servedAt = now();
    this.maybeFinish();
    if (r.quitAt !== undefined) {
      return {
        end: `Reader stopped at chunk ${r.quitAt}/${this.chunks.length}. That stop point is the primary finding.`,
      };
    }
    return { end: "Final reaction recorded. Session complete." };
  }

  progress() {
    return Object.fromEntries(
      [...this.readers.values()].map((r) => [
        r.name,
        {
          chunk: Math.min(r.cursor + 1, this.chunks.length),
          of: this.chunks.length,
          started: r.started !== undefined,
          done: r.done,
          quit_at: r.quitAt ?? null,
        },
      ]),
    );
  }

  private maybeFinish(): void {
    if ([...this.readers.values()].every((r) => r.done)) this.flush();
  }

  // Only now does the text touch disk: every reader is finished, or close was called.
  flush(): void {
    for (const r of this.readers.values()) {
      writeState(join(this.runDir, r.name), {
        draft: "(served)",
        persona: r.persona,
        chunks: this.chunks,
        cursor: r.cursor,
        done: r.done,
        quit_at: r.quitAt ?? null,
        started: r.started ?? now(),
      });
    }
    this.closed = true;
  }

  private adminRoute(action: string): Routed {
    if (action === "progress") return ok(this.progress());
    if (action === "close") {
      this.flush();
      return { status: 200, body: { ok: true, closed: true }, stopAfter: true };
    }
    return NOT_FOUND;
  }

  private readerRoute(r: Reader, method: string, action: string, body: Body): Routed {
    if (action === "start" && method === "GET") return ok(this.start(r));
    if (action === "next" && method === "POST") return ok(this.next(r, body.log));
    if (action === "quit" && method === "POST") return ok(this.quit(r, body.log));
    return NOT_FOUND;
  }

  route(method: string, path: string, body: Body): Routed {
    const parts = path.split("/").filter((p) => p !== "");
    if (parts.length !== 2) return NOT_FOUND;
    const [tok = "", action = ""] = parts;
    if (tok === this.admin) return this.adminRoute(action);
    const reader = this.readers.get(tok);
    if (!reader) return NOT_FOUND;
    return this.readerRoute(reader, method, action, body);
  }
}

const isObject = (v: unknown): v is Body => typeof v === "object" && v !== null && !Array.isArray(v);

// A malformed or non-object body counts as {}.
const parseBody = (text: string): Body => {
  try {
    const value: unknown = JSON.parse(text === "" ? "{}" : text);
    return isObject(value) ? value : {};
  } catch {
    return {};
  }
};

const parseTitles = (specs: string[]): Map<string, string> => {
  const titles = new Map<string, string>();
  for (const spec of specs) {
    const at = spec.indexOf("=");
    if (at >= 0) titles.set(pyStrip(spec.slice(0, at)), pyStrip(spec.slice(at + 1)));
  }
  return titles;
};

// Stop when no reader has been served for 90s after close; stop idle sessions after --idle seconds.
const watchOnce = (feed: Feed, idle: number, stop: () => void): void => {
  const last = feed.lastServed();
  if (feed.closed) {
    if (now() - last > QUIET_AFTER_CLOSE_S) stop();
    return;
  }
  if (idle && feed.anyStarted() && last && now() - last > idle) stop();
};

type ServeOpts = {
  draft: string;
  run: string;
  readers: string;
  persona: string[];
  port: number;
  dwell: number;
  idle: number;
  readyFile?: string;
};

const cmdServe = (o: ServeOpts): void => {
  const names = o.readers
    .split(",")
    .map((n) => pyStrip(n))
    .filter((n) => n !== "");
  const feed = new Feed(o.draft, o.run, names, parseTitles(o.persona), o.dwell);
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: o.port,
    fetch: async (req) => {
      const body = req.method === "POST" ? parseBody(await req.text()) : {};
      const routed = feed.route(req.method, new URL(req.url).pathname, body);
      if (routed.stopAfter) setTimeout(() => stop(), 0);
      return new Response(JSON.stringify(routed.body), {
        status: routed.status,
        headers: { "Content-Type": "application/json" },
      });
    },
  });
  // the piece is flushed on any stop, unless close or completion already wrote it
  const stop = (): void => {
    clearInterval(timer);
    if (!feed.closed) feed.flush();
    server.stop();
  };
  const timer = setInterval(() => watchOnce(feed, o.idle, stop), WATCH_INTERVAL_MS);
  process.once("SIGINT", () => {
    stop();
    process.exit(130);
  });

  const base = `http://127.0.0.1:${server.port}`;
  console.log(`FEED serving ${feed.chunks.length} passages, ${feed.words} words, readers: ${names.join(", ")}`);
  for (const [tok, r] of feed.readers) console.log(`reader ${r.name}: READER_FEED=${base}/${tok}`);
  console.log(`admin: ${base}/${feed.admin}`);
  console.log("Give each reader ONLY its own READER_FEED line. Nothing else about the piece.");
  if (o.readyFile !== undefined) {
    const readers = Object.fromEntries([...feed.readers].map(([tok, r]) => [r.name, `${base}/${tok}`]));
    writeFileSync(o.readyFile, JSON.stringify({ base, admin: `${base}/${feed.admin}`, readers }));
  }
};

// Client side: a reader or the orchestrator talks to a running feed.
const httpCall = (url: string, body: string | undefined): Promise<{ status: number; text: string }> =>
  new Promise((resolve, reject) => {
    const req = http.request(
      url,
      { method: body === undefined ? "GET" : "POST", headers: { "Content-Type": "application/json" } },
      (res) => {
        const parts: Buffer[] = [];
        res.on("data", (chunkBytes: Buffer) => parts.push(chunkBytes));
        res.on("end", () => resolve({ status: res.statusCode ?? 0, text: Buffer.concat(parts).toString("utf8") }));
        res.on("error", reject);
      },
    );
    // node:http ignores proxy environment variables, so 127.0.0.1 is reached directly
    req.setTimeout(FEED_TIMEOUT_MS, () => req.destroy(new Error("timed out")));
    req.on("error", reject);
    req.end(body);
  });

const errorText = (err: unknown): string => (err instanceof Error ? err.message : String(err));

const callFeed = async (base: string, action: string, payload?: unknown): Promise<Reply> => {
  const url = `${base.replace(/\/+$/, "")}/${action}`;
  let res: { status: number; text: string };
  try {
    res = await httpCall(url, payload === undefined ? undefined : JSON.stringify(payload));
  } catch (err) {
    return fail(`feed unreachable at ${base}: ${errorText(err)}. Is the feed still running?`);
  }
  if (res.status >= 400) {
    return fail(`feed error: ${res.status} (wrong READER_FEED address or the feed has closed)`);
  }
  return JSON.parse(res.text) as Reply;
};

const printServed = (res: Reply): void => {
  if (res.refused !== undefined) fail(`REFUSED: ${res.refused}`);
  if (res.error !== undefined) fail(res.error);
  if (res.briefing !== undefined) console.log(res.briefing);
  if (res.end !== undefined) {
    console.log(res.end);
    return;
  }
  console.log(res.header ?? "");
  console.log(res.text ?? "");
  console.log(res.footer ?? "");
};

const served = (feedFlag: string | undefined): string | undefined => feedFlag || process.env.READER_FEED || undefined;

// File mode: the same rules with state in a directory on disk.
const chunkStatus = (state: SessionState, i: number): void => {
  console.log(chunkHeader(i, state.chunks));
  console.log(state.chunks[i] ?? "");
  console.log(chunkFooter());
};

const cmdStartFile = (draft: string | undefined, session: string | undefined, persona: string | undefined): void => {
  if (!draft || !session) {
    fail("file mode needs: feed.ts start <draft> --session <dir>  (or set READER_FEED)");
  }
  const dir = session;
  mkdirSync(dir, { recursive: true });
  const text = readText(draft);
  const chunks = chunk(text);
  const state: SessionState = {
    draft,
    persona: persona || "unnamed",
    chunks,
    cursor: 0,
    done: false,
    started: now(),
  };
  writeState(dir, state);
  writeFileSync(join(dir, "log.jsonl"), "");
  console.log(`SESSION ${dir} | persona: ${state.persona} | ${chunks.length} chunks, ${nwords(text)} words total`);
  console.log(BRIEFING);
  chunkStatus(state, 0);
};

const recordFile = (dir: string, state: SessionState, log: string, quit: boolean): void => {
  const entry = pyStrip(log);
  if (cpLen(entry) < MIN_LOG_CHARS) fail(`REFUSED: ${SHORT_LOG}`);
  appendFileSync(join(dir, "log.jsonl"), `${JSON.stringify({ chunk: state.cursor + 1, quit, entry, t: now() })}\n`);
};

const fileNext = (dir: string, state: SessionState, log: string): void => {
  if (state.done) fail("Session already finished.");
  recordFile(dir, state, log, false);
  state.cursor += 1;
  if (state.cursor >= state.chunks.length) {
    state.done = true;
    writeState(dir, state);
    console.log(
      "END OF PIECE. The reader finished. Add one final log line for the ending itself via: " +
        'feed.ts quit <session> --log "final: ..."',
    );
    return;
  }
  writeState(dir, state);
  chunkStatus(state, state.cursor);
};

const fileQuit = (dir: string, state: SessionState, log: string): void => {
  const finished = state.done || state.cursor >= state.chunks.length - 1;
  recordFile(dir, state, log, !finished);
  state.done = true;
  state.quit_at = finished ? null : state.cursor + 1;
  writeState(dir, state);
  if (state.quit_at) {
    console.log(
      `Reader stopped at chunk ${state.quit_at}/${state.chunks.length}. That stop point is the primary finding.`,
    );
  } else {
    console.log("Final reaction recorded. Session complete.");
  }
};

const one = (p: Parsed, name: string): string | undefined => {
  const v = p.opts[name];
  return typeof v === "string" ? v : undefined;
};

const many = (p: Parsed, name: string): string[] => {
  const v = p.opts[name];
  return Array.isArray(v) ? v : [];
};

const cmdStart = async (p: Parsed): Promise<void> => {
  const base = served(one(p, "feed"));
  if (base) return printServed(await callFeed(base, "start"));
  return cmdStartFile(p.pos[0], one(p, "session"), one(p, "persona"));
};

const cmdMove = async (p: Parsed, action: "next" | "quit"): Promise<void> => {
  const log = one(p, "log") ?? "";
  const base = served(one(p, "feed"));
  if (base) return printServed(await callFeed(base, action, { log }));
  const dir = p.pos[0];
  if (!dir) fail("file mode needs the session dir: feed.ts next <dir> --log ...  (or set READER_FEED)");
  const state = readState(dir);
  if (action === "next") return fileNext(dir, state, log);
  return fileQuit(dir, state, log);
};

const cmdTranscript = (session: string): void => {
  const state = readState(session);
  const entries = readLog(session);
  const outcome = state.quit_at ? `QUIT at chunk ${state.quit_at}` : "finished";
  console.log(`READING TRANSCRIPT | persona: ${state.persona} | ${outcome} of ${state.chunks.length} chunks`);
  entries.forEach((e, i) => {
    const final = i === entries.length - 1 && state.done && !state.quit_at;
    console.log(`[chunk ${e.chunk}] ${markOf(e.quit, final)}${e.entry}`);
  });
};

const markOf = (quit: boolean, final: boolean): string => {
  if (quit) return "QUIT ";
  return final ? "FINAL " : "";
};

const pyBool = (b: boolean): string => (b ? "True" : "False");

const cmdStatus = (session: string): void => {
  const s = readState(session);
  const cursor = Math.min(s.cursor + 1, s.chunks.length);
  console.log(
    `persona=${s.persona} cursor=${cursor}/${s.chunks.length} done=${pyBool(s.done)} quit_at=${s.quit_at ?? "None"}`,
  );
};

const cmdAdmin = async (p: Parsed, action: "progress" | "close"): Promise<void> => {
  const reply = await callFeed(one(p, "admin") ?? "", action);
  console.log(JSON.stringify(reply, undefined, action === "progress" ? 2 : undefined));
};

const COMMANDS: Record<CommandName, CliSpec> = {
  serve: {
    options: {
      run: { required: true },
      readers: { required: true },
      persona: { multiple: true },
      port: {},
      dwell: {},
      idle: {},
      "ready-file": {},
    },
    positionals: ["draft"],
  },
  start: { options: { session: {}, persona: {}, feed: {} }, positionals: ["draft"], minPositionals: 0 },
  next: { options: { log: { required: true }, feed: {} }, positionals: ["session"], minPositionals: 0 },
  quit: { options: { log: { required: true }, feed: {} }, positionals: ["session"], minPositionals: 0 },
  transcript: { options: {}, positionals: ["session"] },
  status: { options: {}, positionals: ["session"] },
  progress: { options: { admin: { required: true } }, positionals: [] },
  close: { options: { admin: { required: true } }, positionals: [] },
};

const serveOpts = (p: Parsed): ServeOpts => ({
  draft: p.pos[0] ?? "",
  run: one(p, "run") ?? "",
  readers: one(p, "readers") ?? "",
  persona: many(p, "persona"),
  port: intOption("port", one(p, "port") ?? "0"),
  dwell: floatOption("dwell", one(p, "dwell") ?? "0.08"),
  idle: floatOption("idle", one(p, "idle") ?? "1800"),
  readyFile: one(p, "ready-file"),
});

type CommandName = "serve" | "start" | "next" | "quit" | "transcript" | "status" | "progress" | "close";

const HANDLERS: Record<CommandName, (p: Parsed) => Promise<void> | void> = {
  serve: (p) => cmdServe(serveOpts(p)),
  start: cmdStart,
  next: (p) => cmdMove(p, "next"),
  quit: (p) => cmdMove(p, "quit"),
  transcript: (p) => cmdTranscript(p.pos[0] ?? ""),
  status: (p) => cmdStatus(p.pos[0] ?? ""),
  progress: (p) => cmdAdmin(p, "progress"),
  close: (p) => cmdAdmin(p, "close"),
};

const COMMAND_NAMES = Object.keys(COMMANDS);

const isCommand = (name: string): name is CommandName => COMMAND_NAMES.includes(name);

export const main = async (argv: string[]): Promise<void> => {
  const [cmd, ...rest] = argv;
  if (cmd === undefined) usageError("the following arguments are required: cmd");
  if (!isCommand(cmd)) {
    const choices = COMMAND_NAMES.map((c) => pyRepr(c)).join(", ");
    usageError(`argument cmd: invalid choice: ${pyRepr(cmd)} (choose from ${choices})`);
  }
  await HANDLERS[cmd](parseCommand(rest, COMMANDS[cmd]));
};

if (import.meta.main) {
  await runMain(() => main(process.argv.slice(2)));
}
