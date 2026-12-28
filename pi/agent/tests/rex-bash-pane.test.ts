import { afterEach, beforeEach, test } from "bun:test";
import { existsSync, readFileSync, statSync } from "node:fs";
import { dirname } from "node:path";
import { assertEquals } from "./assert.ts";
import rexBashPane from "../extensions/rex-bash-pane.ts";

type Handler = (event: unknown, ctx: unknown) => unknown;
type Reply = { code: number; stdout: string };

const originalBlock = process.env.REX_BLOCK;
const originalPaneSetting = process.env.PI_REX_BASH_PANE;
const openedPane: Reply = { code: 0, stdout: JSON.stringify({ block_ids: ["block:bash-1"] }) };
const shutdowns: (() => unknown)[] = [];
const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

beforeEach(() => {
  process.env.REX_BLOCK = "block:test";
  delete process.env.PI_REX_BASH_PANE;
});

afterEach(async () => {
  // Removes the temporary logs left by tests that never shut down.
  await Promise.all(shutdowns.splice(0).map((shutdown) => shutdown()));
  if (originalBlock === undefined) delete process.env.REX_BLOCK;
  else process.env.REX_BLOCK = originalBlock;
  if (originalPaneSetting === undefined) delete process.env.PI_REX_BASH_PANE;
  else process.env.PI_REX_BASH_PANE = originalPaneSetting;
});

const createPi = () => {
  const handlers = new Map<string, Handler>();
  const commands = new Map<string, (args: string, ctx: unknown) => unknown>();
  const splits: { args: string[]; options: unknown }[] = [];
  const closes: string[] = [];
  const notices: [string, string][] = [];
  let openReply: () => Promise<Reply> = () => Promise.resolve(openedPane);
  const ctx = {
    mode: "tui",
    hasUI: true,
    ui: { notify: (message: string, level: string) => notices.push([message, level]) },
  };
  const exec = (command: string, args: string[], options: unknown) => {
    if (command !== "rex") return Promise.resolve({ code: 1, stdout: "" });
    if (args[0] === "block" && args[1] === "close") {
      closes.push(args[2]);
      return Promise.resolve({ code: 0, stdout: "" });
    }
    splits.push({ args, options });
    return openReply();
  };
  rexBashPane({
    on: (name: string, handler: Handler) => handlers.set(name, handler),
    registerCommand: (name: string, { handler }: { handler: (args: string, ctx: unknown) => unknown }) =>
      commands.set(name, handler),
    exec,
  } as never);

  const emit = (name: string, event: object) => handlers.get(name)?.(event, ctx);
  const shutdown = () => emit("session_shutdown", {});
  shutdowns.push(shutdown);
  const start = (command: string, id: string) =>
    emit("tool_execution_start", { toolCallId: id, toolName: "bash", args: { command } });
  const update = (id: string, text: string, details?: unknown) =>
    emit("tool_execution_update", {
      toolCallId: id,
      toolName: "bash",
      args: {},
      partialResult: { content: [{ type: "text", text }], details },
    });
  const end = (id: string, durationMs?: number, error?: string) =>
    emit("tool_execution_end", {
      toolCallId: id,
      toolName: "bash",
      result: { content: [{ type: "text", text: error ?? "final output" }] },
      isError: error !== undefined,
      durationMs,
    });
  const logPath = () => splits[0].args.at(-1) as string;
  const log = () => readFileSync(logPath(), "utf8").split("\n").slice(0, -1);
  // Holds the split reply until the returned function is called.
  const holdOpen = () => {
    let release = () => {};
    openReply = () => new Promise((resolve) => {
      release = () => resolve(openedPane);
    });
    return () => release();
  };

  return {
    ctx,
    splits,
    closes,
    notices,
    start,
    update,
    end,
    logPath,
    log,
    holdOpen,
    setOpen: (reply: () => Promise<Reply>) => {
      openReply = reply;
    },
    shutdown,
    command: (name: string) => commands.get(name)?.("", ctx),
  };
};

test("opens a nonfocusing pane below Pi and closes only that pane on shutdown", async () => {
  const pi = createPi();
  await pi.start("ls", "a");
  assertEquals(pi.splits.length, 1);
  assertEquals(pi.splits[0].args.slice(0, -1), [
    "split", "-b", "block:test", "--split=below", "--ratio", "30", "--focus=false",
    "--label", "Bash", "--shell=none", "--json", "--", "tail", "-n", "+1", "-F",
  ]);
  assertEquals(pi.splits[0].options, { timeout: 5000 });
  await pi.shutdown();
  assertEquals(pi.closes, ["block:bash-1"]);
  assertEquals(existsSync(dirname(pi.logPath())), false);
});

test("opens one pane for parallel calls and tags each line with its call number", async () => {
  const pi = createPi();
  const release = pi.holdOpen();
  await pi.start("ls", "a");
  await pi.start("pwd", "b");
  release();
  await pi.update("a", "one\n");
  await pi.update("b", "two\n");
  assertEquals(pi.splits.length, 1);
  assertEquals(pi.log(), ["[1] $ ls", "[2] $ pwd", "[1] one", "[2] two"]);
});

test("appends only new lines from cumulative updates", async () => {
  const pi = createPi();
  await pi.start("cmd", "a");
  await pi.update("a", "a\n");
  await pi.update("a", "a\nb\n");
  await pi.update("a", "a\nb\nc");
  await pi.end("a", 1200);
  assertEquals(pi.log(), ["[1] $ cmd", "[1] a", "[1] b", "[1] c", "[1] ✓ 1.2s"]);
});

test("shows complete lines before the end and flushes the unfinished last line at the end", async () => {
  const pi = createPi();
  await pi.start("cmd", "a");
  await pi.update("a", "starting\n");
  assertEquals(pi.log(), ["[1] $ cmd", "[1] starting"]);
  await pi.update("a", "starting\nmore");
  assertEquals(pi.log(), ["[1] $ cmd", "[1] starting"]);
  await pi.end("a", 1200);
  assertEquals(pi.log(), ["[1] $ cmd", "[1] starting", "[1] more", "[1] ✓ 1.2s"]);
});

test("marks a failed command without repeating output that was already mirrored", async () => {
  const pi = createPi();
  await pi.start("cmd", "a");
  await pi.update("a", "oops");
  await pi.end("a", 1200, "oops\n\nCommand exited with code 1");
  assertEquals(pi.log(), ["[1] $ cmd", "[1] oops", "[1] ✗ 1.2s"]);
});

test("shows the result when a command fails before producing output", async () => {
  const pi = createPi();
  await pi.start("cmd", "a");
  await pi.end("a", undefined, "Working directory does not exist");
  assertEquals(pi.log(), ["[1] $ cmd", "[1] Working directory does not exist", "[1] ✗"]);
});

test("keeps the part of a command before a carriage return visible", async () => {
  const pi = createPi();
  await pi.start("rm file #\rls", "a");
  assertEquals(pi.log(), ["[1] $ rm file #\\rls"]);
});

test("marks a gap when a truncated update skips lines", async () => {
  const pi = createPi();
  await pi.start("cmd", "a");
  await pi.update("a", "a\n");
  await pi.update("a", "d\ne", { truncation: { totalLines: 5 } });
  await pi.end("a");
  assertEquals(pi.log(), ["[1] $ cmd", "[1] a", "[1] … 2行省略", "[1] d", "[1] e", "[1] ✓"]);
});

test("creates the log readable only by its owner", async () => {
  const pi = createPi();
  await pi.start("ls", "a");
  assertEquals(statSync(pi.logPath()).mode & 0o777, 0o600);
});

test("waits for a pending pane before closing it on shutdown", async () => {
  const pi = createPi();
  const release = pi.holdOpen();
  await pi.start("ls", "a");
  const shutdown = pi.shutdown();
  assertEquals(pi.closes, []);
  release();
  await shutdown;
  assertEquals(pi.closes, ["block:bash-1"]);
  assertEquals(existsSync(dirname(pi.logPath())), false);
});

test("warns once and keeps bash running when the pane cannot open", async () => {
  const failures: (() => Promise<Reply>)[] = [
    () => Promise.resolve({ code: 1, stdout: "" }),
    () => Promise.resolve({ code: 0, stdout: "not json" }),
    () => Promise.reject(new Error("ENOENT")),
  ];
  for (const fail of failures) {
    const pi = createPi();
    pi.setOpen(fail);
    await pi.start("ls", "a");
    await pi.start("pwd", "b");
    await settle();
    await pi.start("date", "c");
    assertEquals(pi.notices.map(([, level]) => level), ["warning"]);
    assertEquals(pi.splits.length, 1);
    assertEquals(existsSync(dirname(pi.logPath())), false);
  }
});

test("stays inactive without REX_BLOCK or outside the TUI", async () => {
  delete process.env.REX_BLOCK;
  const noBlock = createPi();
  await noBlock.start("ls", "a");
  assertEquals(noBlock.splits.length, 0);

  process.env.REX_BLOCK = "block:test";
  const printMode = createPi();
  printMode.ctx.mode = "print";
  await printMode.start("ls", "a");
  assertEquals(printMode.splits.length, 0);
});

test("starts disabled with PI_REX_BASH_PANE=0 and /bash-pane enables it", async () => {
  process.env.PI_REX_BASH_PANE = "0";
  const pi = createPi();
  await pi.start("ls", "a");
  assertEquals(pi.splits.length, 0);
  await pi.command("bash-pane");
  assertEquals(pi.notices.at(-1)?.[1], "info");
  await pi.start("pwd", "b");
  assertEquals(pi.splits.length, 1);
});

test("/bash-pane off closes the pane and removes the log", async () => {
  const pi = createPi();
  await pi.start("ls", "a");
  await pi.command("bash-pane");
  assertEquals(pi.closes, ["block:bash-1"]);
  assertEquals(existsSync(dirname(pi.logPath())), false);
  await pi.update("a", "late\n");
  assertEquals(existsSync(dirname(pi.logPath())), false);
});

test("cleans terminal escapes and keeps only the last progress segment of each line", async () => {
  const pi = createPi();
  await pi.start("cmd", "a");
  await pi.update("a", "\u001b[31mred\u001b[0m\r\n10%\r50%\r\nbel\u0007x\tend\n");
  assertEquals(pi.log(), ["[1] $ cmd", "[1] red", "[1] 50%", "[1] belx\tend"]);
});
