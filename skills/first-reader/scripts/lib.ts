import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { basename, join, normalize } from "node:path";
import { parseArgs } from "node:util";

// Python's str.isspace() set: what \s, str.strip() and str.split() match.
const WS = "\\t\\n\\v\\f\\r\\x1c-\\x1f \\x85\\xa0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000";
// Class bodies for Python's Unicode-aware \w and \d.
export const WORD = "\\p{L}\\p{N}_";
export const DIGIT = "\\p{Nd}";
export const SPACE = `[${WS}]`;

const WS_RUN = new RegExp(`[${WS}]+`, "u");
const BLANK_LINES = new RegExp(`\\n${SPACE}*\\n`, "u");
export const HEADING_RE = new RegExp(`^#{1,6}${SPACE}`, "u");
const WS_EDGES = new RegExp(`^[${WS}]+|[${WS}]+$`, "gu");
const LINE_BREAK = /\r\n|[\n\r\v\f\x1c-\x1e\x85\u2028\u2029]/u;
const NONPRINTABLE = /[\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Cn}\p{Zl}\p{Zp}\p{Zs}]/u;

export class ExitError extends Error {
  readonly code: number;
  constructor(message: string, code = 1) {
    super(message);
    this.code = code;
  }
}

const scriptName = (): string => basename(process.argv[1] ?? "");

// Python sys.exit("msg"): message on stderr, exit 1.
export const fail: (message: string) => never = (message) => {
  throw new ExitError(message);
};

// argparse usage error: exit 2.
export const usageError: (message: string) => never = (message) => {
  throw new ExitError(`${scriptName()}: error: ${message}`, 2);
};

export const runMain = async (main: () => Promise<void> | void): Promise<void> => {
  try {
    await main();
  } catch (err) {
    if (!(err instanceof ExitError)) throw err;
    process.stderr.write(`${err.message}\n`);
    process.exitCode = err.code;
  }
};

export const pyStrip = (s: string): string => s.replace(WS_EDGES, "");

// re.split(r"\n\s*\n") then strip, keeping non-empty paragraphs.
export const paragraphsOf = (text: string): string[] =>
  text
    .split(BLANK_LINES)
    .map((p) => pyStrip(p))
    .filter((p) => p !== "");

export const isDir = (path: string): boolean => existsSync(path) && statSync(path).isDirectory();

export const pySplit = (s: string): string[] => {
  const t = pyStrip(s);
  return t === "" ? [] : t.split(WS_RUN);
};

export const pyLstrip = (s: string, chars: string): string => {
  let i = 0;
  while (i < s.length && chars.includes(s[i] ?? "")) i += 1;
  return s.slice(i);
};

export const pySplitlines = (s: string): string[] => {
  if (s === "") return [];
  const parts = s.split(LINE_BREAK);
  if (parts[parts.length - 1] === "") parts.pop();
  return parts;
};

// Python str.replace: every occurrence, no $-pattern expansion.
export const pyReplace = (s: string, old: string, repl: string): string => {
  if (old === "") return repl + Array.from(s, (c) => c + repl).join("");
  return s.split(old).join(repl);
};

export const cpLen = (s: string): number => Array.from(s).length;

export const cpSlice = (s: string, end: number): string => Array.from(s).slice(0, end).join("");

export const truthy = (v: unknown): boolean => {
  if (v === undefined || v === null || v === false || v === "" || v === 0) return false;
  if (Array.isArray(v)) return v.length > 0;
  if (typeof v === "object") return Object.keys(v).length > 0;
  return true;
};

export const roundTo = (x: number, digits: number): number => Number(x.toFixed(digits));

export const pyRepr = (s: string): string => {
  const quote = s.includes("'") && !s.includes('"') ? '"' : "'";
  return quote + Array.from(s, (c) => escapeChar(c, quote)).join("") + quote;
};

const ESCAPES: Record<string, string> = { "\t": "\\t", "\n": "\\n", "\r": "\\r", "\\": "\\\\" };

const escapeChar = (c: string, quote: string): string => {
  if (c === quote) return `\\${c}`;
  if (ESCAPES[c] !== undefined) return ESCAPES[c];
  if (c === " " || !NONPRINTABLE.test(c)) return c;
  const cp = c.codePointAt(0) ?? 0;
  if (cp < 0x100) return `\\x${cp.toString(16).padStart(2, "0")}`;
  if (cp < 0x10000) return `\\u${cp.toString(16).padStart(4, "0")}`;
  return `\\U${cp.toString(16).padStart(8, "0")}`;
};

export const pyListRepr = (items: string[]): string => `[${items.map(pyRepr).join(", ")}]`;

export const pyPath = (p: string): string => {
  const n = normalize(p);
  return n.length > 1 && n.endsWith("/") ? n.slice(0, -1) : n;
};

// Python reads text in universal-newline mode.
export const readText = (path: string): string => readFileSync(path, "utf8").replace(/\r\n?/g, "\n");

export type LogRecord = { chunk: number; quit: boolean; entry: string; t?: number };

export type SessionState = {
  draft?: string;
  persona: string;
  chunks: string[];
  cursor: number;
  done: boolean;
  quit_at?: number | null;
  started?: number;
};

export const readState = (dir: string): SessionState =>
  JSON.parse(readText(join(dir, "state.json"))) as SessionState;

export const writeState = (dir: string, state: SessionState): void =>
  writeFileSync(join(dir, "state.json"), JSON.stringify(state, undefined, 2));

export const readLog = (dir: string): LogRecord[] =>
  readText(join(dir, "log.jsonl"))
    .split("\n")
    .filter((line) => pyStrip(line) !== "")
    .map((line) => JSON.parse(line) as LogRecord);

const NEG_NUMBER = new RegExp(`^-(${DIGIT}+|${DIGIT}*\\.${DIGIT}+)$`, "u");

// argparse reads "-x" after an option as a value only when it has a space or is a negative number.
const isDashValue = (s: string): boolean =>
  s === "-" || (s.startsWith("-") && (s.includes(" ") || NEG_NUMBER.test(s)));

export const joinDashValues = (argv: string[], valueOptions: string[]): string[] => {
  const out: string[] = [];
  for (let i = 0; i < argv.length; i += 1) {
    const tok = argv[i] ?? "";
    const next = argv[i + 1];
    if (valueOptions.includes(tok) && next !== undefined && isDashValue(next)) {
      out.push(`${tok}=${next}`);
      i += 1;
    } else {
      out.push(tok);
    }
  }
  return out;
};

export type OptionSpec = { multiple?: boolean; required?: boolean };
export type CliSpec = {
  options: Record<string, OptionSpec>;
  positionals: string[];
  minPositionals?: number;
};
export type Opts = Record<string, string | string[] | undefined>;
export type Parsed = { opts: Opts; pos: string[] };

const pickValue = (v: unknown): string | string[] | undefined => {
  if (typeof v === "string") return v;
  if (Array.isArray(v)) return v.filter((x): x is string => typeof x === "string");
  return undefined;
};

const readArgs = (argv: string[], spec: CliSpec) => {
  const options: Record<string, { type: "string"; multiple: boolean }> = {};
  for (const [name, o] of Object.entries(spec.options)) {
    options[name] = { type: "string", multiple: o.multiple === true };
  }
  const valueFlags = Object.keys(options).map((name) => `--${name}`);
  try {
    return parseArgs({ args: joinDashValues(argv, valueFlags), options, strict: true, allowPositionals: true });
  } catch (err) {
    return usageError(err instanceof Error ? err.message : String(err));
  }
};

// argparse-style parsing: required options, required and optional positionals.
export const parseCommand = (argv: string[], spec: CliSpec): Parsed => {
  const { values, positionals } = readArgs(argv, spec);
  const opts: Opts = {};
  for (const name of Object.keys(spec.options)) opts[name] = pickValue(values[name]);
  const missing: string[] = Object.keys(spec.options)
    .filter((name) => spec.options[name]?.required === true && opts[name] === undefined)
    .map((name) => `--${name}`);
  const minPositionals = spec.minPositionals ?? spec.positionals.length;
  missing.push(...spec.positionals.slice(positionals.length, minPositionals));
  if (missing.length > 0) usageError(`the following arguments are required: ${missing.join(", ")}`);
  if (positionals.length > spec.positionals.length) {
    usageError(`unrecognized arguments: ${positionals.slice(spec.positionals.length).join(" ")}`);
  }
  return { opts, pos: positionals };
};

export const intOption = (name: string, raw: string): number => {
  const text = raw.trim();
  if (!/^[+-]?[0-9]+$/.test(text)) usageError(`argument --${name}: invalid int value: ${pyRepr(raw)}`);
  return Number(text);
};

export const floatOption = (name: string, raw: string): number => {
  const text = raw.trim();
  if (!/^[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$/.test(text)) {
    usageError(`argument --${name}: invalid float value: ${pyRepr(raw)}`);
  }
  return Number(text);
};
