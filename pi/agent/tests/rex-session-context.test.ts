import { afterEach, beforeEach, test } from "bun:test";
import { assertEquals } from "./assert.ts";
import rexSessionContext from "../extensions/rex-session-context.ts";

type Handler = (event: unknown, ctx: unknown) => unknown;
type Exec = () => Promise<{ code: number; stdout: string }>;
interface Tool {
  execute: (
    id: string,
    params: { title: string },
    signal: undefined,
    onUpdate: undefined,
    ctx: unknown,
  ) => Promise<unknown>;
}

const originalBlock = process.env.REX_BLOCK;
const guide: Exec = async () => ({ code: 0, stdout: "Rex guide.\n" });

beforeEach(() => {
  process.env.REX_BLOCK = "block:test";
});

afterEach(() => {
  if (originalBlock === undefined) {
    delete process.env.REX_BLOCK;
    return;
  }
  process.env.REX_BLOCK = originalBlock;
});

const createPi = (exec = guide) => {
  const handlers = new Map<string, Handler>();
  const entries: unknown[] = [];
  const labels: unknown[] = [];
  const state: { name?: string; tool?: Tool } = {};
  const ctx = { mode: "tui", sessionManager: { getEntries: () => entries } };
  const emit = (name: string, event: object) => handlers.get(name)?.(event, ctx);
  const setName = (name: string) => {
    state.name = name;
    return emit("session_info_changed", { name });
  };
  const load = () =>
    rexSessionContext({
      on: (name: string, handler: Handler) => handlers.set(name, handler),
      registerTool: (tool: Tool) => {
        state.tool = tool;
      },
      appendEntry: (customType: string, data: unknown) =>
        entries.push({ type: "custom", customType, data }),
      getSessionName: () => state.name,
      setSessionName: setName,
      exec: (_command: string, args: string[]) => {
        if (args[1] === "rename") labels.push(args.at(-1));
        return exec();
      },
    } as never);
  const start = (reason = "startup") => emit("session_start", { reason });
  const setTitle = (title: string) =>
    state.tool?.execute("id", { title }, undefined, undefined, ctx);
  load();
  return { ctx, emit, labels, load, setName, setTitle, start, state };
};

test("adds the Rex guide to the system prompt inside Rex", async () => {
  const pi = createPi();
  await pi.start();
  const result = await pi.emit("before_agent_start", { systemPrompt: "base" });
  const { systemPrompt } = result as { systemPrompt: string };
  assertEquals(systemPrompt.startsWith("base\n\nRex guide.\n\n"), true);
  assertEquals(systemPrompt.includes("set_session_title"), true);
});

test("updates the Pi name and Rex label every time the task changes", async () => {
  const pi = createPi();
  await pi.start();
  await pi.setTitle("fix-login");
  await pi.setTitle("add-search");
  assertEquals(pi.state.name, "add-search");
  assertEquals(pi.labels, ["fix-login", "add-search"]);
});

test("keeps a name the user set and shows it in Rex", async () => {
  const pi = createPi();
  await pi.start();
  await pi.setTitle("fix-login");
  await pi.setName("my name");
  await pi.setTitle("add-search");
  assertEquals(pi.state.name, "my name");
  assertEquals(pi.labels, ["fix-login", "my name"]);
});

test("still updates an automatic name after Pi restarts", async () => {
  const pi = createPi();
  await pi.start();
  await pi.setTitle("fix-login");
  pi.load();
  await pi.start();
  await pi.setTitle("add-search");
  assertEquals(pi.state.name, "add-search");
});

test("shows the name of a session opened with /resume or pi --continue", async () => {
  for (const reason of ["resume", "startup"]) {
    const pi = createPi();
    pi.state.name = "old-task";
    await pi.start(reason);
    assertEquals(pi.labels, ["old-task"]);
  }
});

test("does nothing outside Rex", async () => {
  delete process.env.REX_BLOCK;
  const pi = createPi();
  await pi.start();
  await pi.setName("my name");
  assertEquals(await pi.emit("before_agent_start", { systemPrompt: "base" }), undefined);
  assertEquals(pi.state.tool, undefined);
  assertEquals(pi.labels, []);
});

test("non-interactive child Pi does not rename the parent's session", async () => {
  const pi = createPi();
  pi.ctx.mode = "print";
  await pi.start();
  await pi.setName("child");
  assertEquals(pi.state.tool, undefined);
  assertEquals(pi.labels, []);
});

test("keeps working when rex is unavailable", async () => {
  const pi = createPi(() => Promise.reject(new Error("ENOENT")));
  await pi.start();
  await pi.setTitle("fix-login");
  assertEquals(pi.state.name, "fix-login");
});
