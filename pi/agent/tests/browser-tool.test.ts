import { afterEach, beforeEach, test } from "bun:test";
import assert from "node:assert/strict";
import {
  appendFileSync,
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import browserTool, {
  isLoopbackOrigin,
} from "../browser/browser-tool.ts";

type ToolContent = { type: string; text?: string; data?: string; mimeType?: string };
type BrowserTool = {
  name: string;
  executionMode?: string;
  execute: (
    id: string,
    params: { args: string[] },
    signal: undefined,
    onUpdate: undefined,
    ctx: undefined,
  ) => Promise<{ content: ToolContent[]; details: unknown }>;
};

const ORIGIN = "http://localhost:3000";
const KEY = "123-456";

// The fake CLI records every argv, keeps the current URL in a file, and only
// emulates the commands these tests need.
const FAKE_CLI = `#!${process.execPath}
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
const env = process.env;
const argv = process.argv.slice(2);
appendFileSync(env.FAKE_LOG, JSON.stringify(argv) + "\\n");
const cli = argv.slice(4);
const [name, sub] = cli;
if (name === "get" && sub === "url") {
  if (env.FAKE_URL_FAILS_AFTER && readFileSync(env.FAKE_LOG, "utf8").includes(env.FAKE_URL_FAILS_AFTER)) process.exit(1);
  process.stdout.write(readFileSync(env.FAKE_STATE, "utf8"));
} else if (name === "eval") {
  writeFileSync(env.FAKE_STATE, JSON.parse(cli[1].slice("location.href=".length)));
} else if (name === "screenshot") {
  writeFileSync(cli[1], "png-bytes");
} else {
  if (env.FAKE_ERROR) {
    process.stderr.write(env.FAKE_ERROR);
    process.exit(1);
  }
  if (name === "click" && env.FAKE_CLICK_URL) writeFileSync(env.FAKE_STATE, env.FAKE_CLICK_URL);
  process.stdout.write(env.FAKE_OUTPUT ?? "");
}
`;

let root: string;
let binDir: string;
let outDir: string;
let logPath: string;
let statePath: string;
let savedEnv: NodeJS.ProcessEnv;

beforeEach(() => {
  // Arrange: a fresh fake CLI on PATH and a private output directory per test.
  root = mkdtempSync(path.join(tmpdir(), "browser-tool-"));
  binDir = path.join(root, "bin");
  outDir = path.join(root, "out");
  logPath = path.join(root, "cli.log");
  statePath = path.join(root, "url");
  mkdirSync(binDir);
  mkdirSync(outDir);
  const cliPath = path.join(binDir, "terminal-browser");
  writeFileSync(cliPath, FAKE_CLI);
  chmodSync(cliPath, 0o755);
  savedEnv = { ...process.env };
});

afterEach(() => {
  for (const key of Object.keys(process.env)) {
    if (!(key in savedEnv)) delete process.env[key];
  }
  Object.assign(process.env, savedEnv);
  rmSync(root, { recursive: true, force: true });
});

const useBrowser = (
  overrides: Record<string, string | undefined> = {},
  startUrl = `${ORIGIN}/`,
) => {
  writeFileSync(statePath, startUrl);
  const env: Record<string, string | undefined> = {
    BROWSER_DELEGATE_KEY: KEY,
    BROWSER_DELEGATE_ORIGIN: ORIGIN,
    BROWSER_DELEGATE_OUT: outDir,
    BROWSER_DELEGATE_MAX_ACTIONS: "60",
    PATH: `${binDir}${path.delimiter}${savedEnv.PATH ?? ""}`,
    FAKE_LOG: logPath,
    FAKE_STATE: statePath,
    FAKE_OUTPUT: "visible text",
    FAKE_ERROR: undefined,
    FAKE_CLICK_URL: undefined,
    FAKE_URL_FAILS_AFTER: undefined,
    ...overrides,
  };
  for (const [key, value] of Object.entries(env)) {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
  return loadTool();
};

const loadTool = () => {
  let registered: BrowserTool | undefined;
  browserTool({
    registerTool: (tool: BrowserTool) => {
      registered = tool;
    },
  } as never);
  return registered;
};

const run = (tool: BrowserTool | undefined, args: string[]) => {
  assert.ok(tool, "browser tool is not registered");
  return tool.execute("call-1", { args }, undefined, undefined, undefined);
};

const readLog = (): string[][] => {
  if (!existsSync(logPath)) return [];
  return readFileSync(logPath, "utf8")
    .split("\n")
    .filter(Boolean)
    .map((line) => JSON.parse(line) as string[]);
};

const cliCalls = () => readLog().map((argv) => argv.slice(4));

test("accepts only loopback origins written as URL origins", () => {
  for (const origin of [
    "http://localhost:3000",
    "https://app.localhost",
    "http://127.0.0.1:8080",
    "http://[::1]:3000",
  ]) {
    assert.equal(isLoopbackOrigin(origin), true, origin);
  }
  for (const origin of [
    "https://example.com",
    "http://localhost.example.com",
    "http://127.0.0.1.nip.io",
    "http://localhost:3000/",
    "http://user@localhost:3000",
    "ftp://localhost",
  ]) {
    assert.equal(isLoopbackOrigin(origin), false, origin);
  }
});

test("registers no tool when the runner environment is invalid", () => {
  for (const overrides of [
    { BROWSER_DELEGATE_ORIGIN: "https://example.com" },
    { BROWSER_DELEGATE_KEY: undefined },
    { BROWSER_DELEGATE_MAX_ACTIONS: "0" },
    { BROWSER_DELEGATE_MAX_ACTIONS: `1${"0".repeat(309)}` },
    { BROWSER_DELEGATE_OUT: "relative/out" },
  ]) {
    assert.equal(useBrowser(overrides), undefined, JSON.stringify(overrides));
  }
});

test("registers one browser tool that runs sequentially", () => {
  const tool = useBrowser();
  assert.equal(tool?.name, "browser");
  assert.equal(tool?.executionMode, "sequential");
});

test("runs allowed commands through the CLI with the browser key", async () => {
  const tool = useBrowser();
  await run(tool, ["snapshot", "-i"]);
  await run(tool, ["fill", "@e1", "-5"]);
  await run(tool, ["wait", "--text", "Done"]);
  await run(tool, ["set", "viewport", "390", "844"]);
  await run(tool, ["find", "label", "Name", "fill", "Bob"]);
  assert.deepEqual(cliCalls().filter((argv) => argv[0] !== "get"), [
    ["snapshot", "-i"],
    ["fill", "@e1", "-5"],
    ["wait", "--text", "Done"],
    ["set", "viewport", "390", "844"],
    ["find", "label", "Name", "fill", "Bob"],
  ]);
  for (const argv of readLog()) assert.deepEqual(argv.slice(0, 4), ["action", "--browser", KEY, "--"]);
});

test("rejects disallowed commands and -- flags before the CLI runs", async () => {
  const tool = useBrowser();
  for (const args of [
    ["eval", "document.title"],
    ["open", "https://evil.example"],
    ["cookies"],
    ["get", "html", "@e1"],
    ["get", "cdp-url"],
    ["is", "editable", "@e1"],
    ["set", "geo", "1", "2"],
    ["set", "viewport", "0", "800"],
    ["network", "har", "start"],
    ["snapshot", "--cdp", "9222"],
    ["click", "--session", "other", "@e1"],
    ["click", "-p", "ios", "@e1"],
    ["fill", "@e1", "-p"],
    ["set", "viewport", "100000", "800"],
    ["wait", "--load", "load"],
    ["wait", "--text"],
    ["wait", "--text", "--session"],
    ["console", "extra"],
    ["find", "text", "Save", "eval"],
    ["find", "role", "button", "click"],
    ["screenshot", "../escape"],
  ]) {
    await assert.rejects(run(tool, args), Error, JSON.stringify(args));
  }
  assert.deepEqual(readLog(), []);
});

test("goto navigates with eval on the same origin and rejects other origins", async () => {
  const tool = useBrowser();
  await run(tool, ["goto", "/dashboard?tab=1"]);
  assert.deepEqual(cliCalls(), [
    ["get", "url"],
    ["eval", `location.href="${ORIGIN}/dashboard?tab=1"`],
    ["wait", "--load", "load"],
    ["get", "url"],
  ]);
  const before = readLog().length;
  await assert.rejects(run(tool, ["goto", "//evil.example/x"]));
  assert.equal(readLog().length, before);
});

test("withholds output and reports only the origin when a command leaves it", async () => {
  const tool = useBrowser({
    FAKE_CLICK_URL: "https://evil.example/private?token=1",
    FAKE_OUTPUT: "secret page text",
  });
  const error = await run(tool, ["click", "@e1"]).then(
    () => undefined,
    (caught: unknown) => caught,
  );
  assert.ok(error instanceof Error);
  assert.match(error.message, /outside the allowed origin/);
  assert.ok(error.message.includes(ORIGIN));
  assert.doesNotMatch(error.message, /secret|private|token|evil/);
});

test("does not act on a page that is already outside the origin", async () => {
  const tool = useBrowser({}, "https://evil.example/");
  await assert.rejects(run(tool, ["click", "@e1"]), /outside the allowed origin/);
  await assert.rejects(run(tool, ["screenshot", "page"]), /outside the allowed origin/);
  assert.deepEqual(cliCalls(), [["get", "url"], ["get", "url"]]);
});

test("goto clears logs recorded outside the origin before the child can read them", async () => {
  const tool = useBrowser({}, "https://evil.example/");
  await run(tool, ["goto", "/"]);
  assert.deepEqual(cliCalls().slice(-3), [["console", "--clear"], ["network", "requests", "--clear"], ["get", "url"]]);
});

test("deletes a screenshot when the origin cannot be confirmed afterwards", async () => {
  const tool = useBrowser({ FAKE_URL_FAILS_AFTER: "screenshot" });
  await assert.rejects(run(tool, ["screenshot", "page"]));
  assert.equal(existsSync(path.join(outDir, "page.png")), false);
});

test("reports a missing CLI without echoing the arguments", async () => {
  const tool = useBrowser({ PATH: outDir });
  await assert.rejects(run(tool, ["snapshot"]), /ENOENT/);
});

test("points to find when a ref is lost to another tab with the same URL", async () => {
  const tool = useBrowser({ FAKE_ERROR: "✗ Unknown ref: e6" });
  await assert.rejects(run(tool, ["click", "@e6"]), /Unknown ref: e6[\s\S]*\["find", "text"/);
});

test("stops accepting commands after the action limit", async () => {
  const tool = useBrowser({ BROWSER_DELEGATE_MAX_ACTIONS: "2" });
  await run(tool, ["snapshot", "-i"]);
  await run(tool, ["snapshot", "-i"]);
  await assert.rejects(run(tool, ["snapshot", "-i"]), /Action limit of 2/);
  assert.equal(cliCalls().filter((argv) => argv[0] === "snapshot").length, 2);
});

test("screenshot saves a png under the output directory and returns it as an image", async () => {
  const tool = useBrowser();
  const result = await run(tool, ["screenshot", "login-form"]);
  const file = path.join(outDir, "login-form.png");
  assert.equal(readFileSync(file, "utf8"), "png-bytes");
  assert.deepEqual(result.content, [
    { type: "text", text: `Screenshot saved: ${file}` },
    {
      type: "image",
      data: Buffer.from("png-bytes").toString("base64"),
      mimeType: "image/png",
    },
  ]);
});

test("truncates long text output with a notice", async () => {
  const tool = useBrowser({ FAKE_OUTPUT: "a".repeat(25_000) });
  const result = await run(tool, ["console"]);
  const text = result.content[0]?.text ?? "";
  assert.ok(text.startsWith("a".repeat(20_000)));
  assert.match(text, /\[truncated: 5000 characters omitted\]$/);
});
