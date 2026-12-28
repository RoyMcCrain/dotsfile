import { execFile } from "node:child_process";
import { statSync } from "node:fs";
import { readFile, rm } from "node:fs/promises";
import path from "node:path";
import { promisify } from "node:util";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const execFileAsync = promisify(execFile);
const COMMAND_TIMEOUT_MS = 60_000;
const MAX_CLI_BUFFER_BYTES = 8 * 1024 * 1024;
const MAX_TEXT_CHARS = 20_000;
const KEY_PATTERN = /^[0-9]+-[0-9]+$/;
const POSITIVE_INT = /^[1-9][0-9]{0,3}$/;
const SCREENSHOT_NAME = /^[a-z0-9][a-z0-9_-]{0,63}$/;
const GET_FIELDS = ["text", "value", "attr", "title", "url", "count", "box", "styles"];
const IS_FIELDS = ["visible", "enabled", "checked"];
const FIND_LOCATORS = ["text", "label", "placeholder"];
const FIND_ACTIONS = ["click", "fill", "check", "uncheck", "hover", "text"];
// terminal-browser switches tabs to tell same-URL tabs apart, even across panes, and that clears refs.
const LOST_REF_HINT =
  'Refs do not work while another tab has the same URL. Use ["find", "text", "<visible text>", "click"] or ["find", "label", "<label>", "fill", "<value>"] instead.';
const PLAIN_COMMANDS = [
  "click", "dblclick", "fill", "type", "press", "hover", "focus", "check",
  "uncheck", "select", "scroll", "scrollintoview", "reload",
];

export type BrowserConfig = { key: string; origin: string; out: string; maxActions: number };

export type Plan =
  | { kind: "goto"; url: string }
  | { kind: "screenshot"; cliArgs: string[]; file: string }
  | { kind: "command"; cliArgs: string[] };

type Rule = (args: string[]) => boolean;

const isLoopbackHost = (hostname: string) =>
  hostname === "localhost" || hostname.endsWith(".localhost") || hostname === "127.0.0.1" || hostname === "[::1]";

export const isLoopbackOrigin = (value: string) => {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return false;
  }
  return (url.protocol === "http:" || url.protocol === "https:") && isLoopbackHost(url.hostname) && url.origin === value;
};

const isAbsoluteDir = (dir: string) => {
  if (!path.isAbsolute(dir)) return false;
  try {
    return statSync(dir).isDirectory();
  } catch {
    return false;
  }
};

const envValue = (env: Record<string, string | undefined>, name: string) => env[name] ?? "";

export const readConfig = (env: Record<string, string | undefined>): BrowserConfig | undefined => {
  const key = envValue(env, "BROWSER_DELEGATE_KEY");
  const origin = envValue(env, "BROWSER_DELEGATE_ORIGIN");
  const out = envValue(env, "BROWSER_DELEGATE_OUT");
  const maxActions = envValue(env, "BROWSER_DELEGATE_MAX_ACTIONS");
  const valid = KEY_PATTERN.test(key) && isLoopbackOrigin(origin) && POSITIVE_INT.test(maxActions) && isAbsoluteDir(out);
  if (!valid) return undefined;
  return { key, origin, out, maxActions: Number(maxActions) };
};

// agent-browser parses global flags such as --cdp and -p (provider) anywhere, even in a fill value.
const FLAG = /^-[-a-zA-Z]/;
const ALLOWED_FLAGS = ["snapshot -i", "wait --text"];
const hasFlag = (args: string[]) =>
  args.some((arg, index) => FLAG.test(arg) && !(index === 1 && ALLOWED_FLAGS.includes(`${args[0]} ${arg}`)));

const COMMAND_RULES = new Map<string, Rule>([
  ["snapshot", (args) => args.length === 1 || (args.length === 2 && args[1] === "-i")],
  ["get", (args) => args.length >= 2 && GET_FIELDS.includes(args[1] ?? "")],
  ["is", (args) => args.length >= 2 && IS_FIELDS.includes(args[1] ?? "")],
  ["find", (args) => FIND_LOCATORS.includes(args[1] ?? "") && FIND_ACTIONS.includes(args[3] ?? "")],
  ["wait", (args) => args.length === (args[1] === "--text" ? 3 : 2) && args[args.length - 1] !== ""],
  ["set", (args) => args.length === 4 && args[1] === "viewport" && POSITIVE_INT.test(args[2] ?? "") && POSITIVE_INT.test(args[3] ?? "")],
  ["console", (args) => args.length === 1],
  ["network", (args) => args.length === 2 && args[1] === "requests"],
  ...PLAIN_COMMANDS.map((name): [string, Rule] => [name, () => true]),
]);

const isAllowedCommand = (args: string[]) => {
  const rule = COMMAND_RULES.get(args[0] ?? "");
  return rule !== undefined && !hasFlag(args) && rule(args);
};

const planGoto = (operands: string[], origin: string): Plan => {
  const [target = ""] = operands;
  if (operands.length !== 1 || !target.startsWith("/")) throw new Error("goto takes one path that starts with /");
  const url = new URL(target, origin);
  if (url.origin !== origin) throw new Error("goto must stay on the allowed origin");
  return { kind: "goto", url: url.href };
};

const planScreenshot = (operands: string[], out: string): Plan => {
  const [name = ""] = operands;
  if (operands.length !== 1 || !SCREENSHOT_NAME.test(name)) {
    throw new Error("screenshot takes a name of lowercase letters, digits, _ or - (up to 64 characters)");
  }
  const file = path.join(out, `${name}.png`);
  return { kind: "screenshot", cliArgs: ["screenshot", file], file };
};

export const planCommand = (args: string[], config: Pick<BrowserConfig, "origin" | "out">): Plan => {
  const [name, ...operands] = args;
  if (name === "goto") return planGoto(operands, config.origin);
  if (name === "screenshot") return planScreenshot(operands, config.out);
  if (!isAllowedCommand(args)) throw new Error("command is not allowed; use only the listed browser commands");
  return { kind: "command", cliArgs: args };
};

export const truncate = (text: string) =>
  text.length <= MAX_TEXT_CHARS
    ? text
    : `${text.slice(0, MAX_TEXT_CHARS)}\n[truncated: ${text.length - MAX_TEXT_CHARS} characters omitted]`;

// error.message contains the full command line, so report only the code.
const cliFailure = (error: unknown) => {
  const { stderr, code, killed } = error as { stderr?: unknown; code?: unknown; killed?: boolean };
  const message = typeof stderr === "string" ? stderr.trim() : "";
  if (message === "") return `terminal-browser failed without a message (${killed ? "timed out" : `code ${code}`})`;
  return message.includes("Unknown ref") ? `${message}\n${LOST_REF_HINT}` : message;
};

const runCli = async (config: BrowserConfig, cliArgs: string[], signal: AbortSignal | undefined) => {
  try {
    const { stdout } = await execFileAsync(
      "terminal-browser",
      ["action", "--browser", config.key, "--", ...cliArgs],
      { timeout: COMMAND_TIMEOUT_MS, maxBuffer: MAX_CLI_BUFFER_BYTES, signal },
    );
    return stdout;
  } catch (error) {
    throw new Error(truncate(cliFailure(error)));
  }
};

const isOnOrigin = (url: string, origin: string) => {
  try {
    return new URL(url).origin === origin;
  } catch {
    return false;
  }
};

const stillOnOrigin = async (config: BrowserConfig, signal: AbortSignal | undefined) => {
  const url = await runCli(config, ["get", "url"], signal);
  return isOnOrigin(url.trim(), config.origin);
};

const outsideMessage = (origin: string) =>
  `The page is outside the allowed origin ${origin}. Use goto with a path on that origin to return.`;

const textResult = (text: string) => ({
  content: [{ type: "text" as const, text: truncate(text || "(no output)") }],
  details: undefined,
});

const screenshotResult = async (file: string) => ({
  content: [
    { type: "text" as const, text: `Screenshot saved: ${file}` },
    { type: "image" as const, data: (await readFile(file)).toString("base64"), mimeType: "image/png" },
  ],
  details: undefined,
});

const runGoto = async (url: string, config: BrowserConfig, signal: AbortSignal | undefined) => {
  const wasOnOrigin = await stillOnOrigin(config, signal);
  await runCli(config, ["eval", `location.href=${JSON.stringify(url)}`], signal);
  await runCli(config, ["wait", "--load", "load"], signal);
  if (wasOnOrigin) return textResult("Navigated and waited for load.");
  // The logs still hold entries from the outside page.
  await runCli(config, ["console", "--clear"], signal);
  await runCli(config, ["network", "requests", "--clear"], signal);
  return textResult("Returned to the allowed origin. Console and network logs were cleared.");
};

const runPlan = async (plan: Plan, config: BrowserConfig, signal: AbortSignal | undefined) => {
  if (plan.kind === "goto") return runGoto(plan.url, config, signal);
  if (plan.kind === "screenshot") {
    await runCli(config, plan.cliArgs, signal);
    return screenshotResult(plan.file);
  }
  return textResult(await runCli(config, plan.cliArgs, signal));
};

// The page is checked again after every command. Output from a command that left the origin is dropped.
const runChecked = async (plan: Plan, config: BrowserConfig, signal: AbortSignal | undefined) => {
  const outcome = await runPlan(plan, config, signal).then(
    (result) => ({ result }),
    (error: unknown) => ({ error }),
  );
  let onOrigin = false;
  try {
    onOrigin = await stillOnOrigin(config, signal);
  } finally {
    if (!onOrigin && plan.kind === "screenshot") await rm(plan.file, { force: true });
  }
  if (!onOrigin) throw new Error(outsideMessage(config.origin));
  if ("error" in outcome) throw outcome.error;
  return outcome.result;
};

const runAccepted = async (plan: Plan, config: BrowserConfig, signal: AbortSignal | undefined) => {
  if (plan.kind !== "goto" && !(await stillOnOrigin(config, signal))) throw new Error(outsideMessage(config.origin));
  return runChecked(plan, config, signal);
};

export default function (pi: ExtensionAPI) {
  // Fail closed: without a valid runner environment the child gets no browser tool.
  const config = readConfig(process.env);
  if (!config) return;
  let accepted = 0;
  pi.registerTool({
    name: "browser",
    label: "Browser",
    executionMode: "sequential",
    description: "Runs one terminal-browser command on the allowed origin. Pass the command and its arguments as args, e.g. [\"snapshot\", \"-i\"].",
    parameters: Type.Object({
      args: Type.Array(Type.String(), { minItems: 1, description: "Command and arguments, e.g. [\"click\", \"@e1\"]" }),
    }),
    execute: async (_id, params, signal) => {
      const plan = planCommand(params.args, config);
      if (accepted >= config.maxActions) {
        throw new Error(`Action limit of ${config.maxActions} reached. Stop and report the results so far.`);
      }
      accepted += 1;
      return runAccepted(plan, config, signal);
    },
  });
}
