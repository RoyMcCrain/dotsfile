import { afterEach, beforeEach, test } from "bun:test";
import { assertEquals } from "./assert.ts";
import rexSessionContext from "../extensions/rex-session-context.ts";

type Handler = (event: unknown, ctx: unknown) => unknown;
type Exec = (command: string, args: string[]) => Promise<{ code: number; stdout: string }>;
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
const originalTaskTabs = process.env.PI_REX_TASK_TABS;
const guide: Exec = async (_command, args) => {
  if (args[0] === "whoami") return { code: 0, stdout: '{"window_id":"w1"}' };
  return { code: 0, stdout: "Rex guide.\n" };
};

beforeEach(() => {
  process.env.REX_BLOCK = "block:test";
  delete process.env.PI_REX_TASK_TABS;
});

afterEach(() => {
  if (originalBlock === undefined) delete process.env.REX_BLOCK;
  else process.env.REX_BLOCK = originalBlock;
  if (originalTaskTabs === undefined) delete process.env.PI_REX_TASK_TABS;
  else process.env.PI_REX_TASK_TABS = originalTaskTabs;
});

const createPi = (exec = guide, initialWindowLabel = "Window 12345678") => {
  const handlers = new Map<string, Handler>();
  const entries: unknown[] = [];
  const labels: unknown[] = [];
  const tabLabels: unknown[] = [];
  const targets = new Set<string | undefined>();
  let windowLabel = initialWindowLabel;
  let failWindowRename = false;
  let failWindowList = false;
  let holdWindowRename = false;
  let releaseWindowRename: (() => void) | undefined;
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
      exec: (command: string, args: string[]) => {
        if (command !== "rex") return Promise.resolve({ code: 1, stdout: "" });
        if (args[0] === "session" && args[1] === "rename") labels.push(args.at(-1));
        if (args[0] === "window" && args[1] === "rename") {
          targets.add(args.at(-2));
          if (failWindowRename) return Promise.resolve({ code: 1, stdout: "" });
          if (holdWindowRename) {
            holdWindowRename = false;
            return new Promise((resolve) => {
              releaseWindowRename = () => {
                tabLabels.push(args.at(-1));
                windowLabel = args.at(-1) ?? "";
                resolve({ code: 0, stdout: "" });
              };
            });
          }
          tabLabels.push(args.at(-1));
          windowLabel = args.at(-1) ?? "";
          return Promise.resolve({ code: 0, stdout: "" });
        }
        if (args[0] === "window" && args[1] === "ls") {
          if (failWindowList) return Promise.resolve({ code: 1, stdout: "" });
          return Promise.resolve({ code: 0, stdout: JSON.stringify({ windows: [{ window_id: "other", label: "Other tab" }, { window_id: "w1", label: windowLabel }] }) });
        }
        return exec(command, args);
      },
    } as never);
  const start = (reason = "startup") => emit("session_start", { reason });
  const manualRename = (label: string) => {
    windowLabel = label;
  };
  const failRename = (fail: boolean) => {
    failWindowRename = fail;
  };
  const failList = (fail: boolean) => {
    failWindowList = fail;
  };
  const holdRename = () => {
    holdWindowRename = true;
  };
  const releaseRename = () => releaseWindowRename?.();
  const waitForRename = async () => {
    while (!releaseWindowRename) await Promise.resolve();
  };
  const setTitle = (title: string) =>
    state.tool?.execute("id", { title }, undefined, undefined, ctx);
  load();
  return { ctx, emit, labels, tabLabels, targets, load, manualRename, failRename, failList, holdRename, releaseRename, waitForRename, setName, setTitle, start, state };
};

test("enables Rex progress tabs and renames the owner tab while work runs", async () => {
  const pi = createPi();
  await pi.start();
  await pi.emit("agent_start", {});
  assertEquals(process.env.PI_REX_TASK_TABS, "1");
  assertEquals(pi.tabLabels.at(-1), "🟢 作業中");
  await pi.emit("tool_result", {
    toolName: "timeline_tasks",
    input: { tasks: [{ id: "x", title: "予約APIを修正", status: "in_progress" }] },
  });
  assertEquals(pi.tabLabels.at(-1), "🟢 予約APIを修正");
  await pi.emit("agent_settled", {});
  assertEquals(pi.tabLabels.at(-1), "🔷 待機中");
  await pi.emit("session_shutdown", {});
  assertEquals(pi.tabLabels.at(-1), "");
  assertEquals([...pi.targets], ["w1"]);
  assertEquals(process.env.PI_REX_TASK_TABS, undefined);
});

test("task-tab opt-out keeps main progress but does not enable separate task tabs", async () => {
  process.env.PI_REX_TASK_TABS = "0";
  const pi = createPi();
  await pi.start();
  await pi.emit("agent_start", {});
  assertEquals(process.env.PI_REX_TASK_TABS, "0");
  assertEquals(pi.tabLabels, ["🔷 待機中", "🟢 作業中"]);
  await pi.emit("session_shutdown", {});
  assertEquals(process.env.PI_REX_TASK_TABS, "0");
});

test("does not restore a tab after the user renames it during the session", async () => {
  const pi = createPi();
  await pi.start();
  await pi.emit("agent_start", {});
  pi.manualRename("手動の名前");
  await pi.emit("session_shutdown", {});
  assertEquals(pi.tabLabels, ["🔷 待機中", "🟢 作業中"]);
});

test("retries transient Rex tab failures on the next event", async () => {
  const pi = createPi();
  await pi.start();
  pi.failRename(true);
  await pi.emit("agent_start", {});
  assertEquals(pi.tabLabels, ["🔷 待機中"]);
  pi.failRename(false);
  pi.failList(true);
  await pi.emit("agent_start", {});
  assertEquals(pi.tabLabels, ["🔷 待機中"]);
  pi.failList(false);
  await pi.emit("agent_start", {});
  assertEquals(pi.tabLabels, ["🔷 待機中", "🟢 作業中"]);
});

test("does not restore a manually renamed tab after the user picks its former auto label", async () => {
  const pi = createPi();
  await pi.start();
  await pi.emit("agent_start", {});
  pi.manualRename("手動の名前");
  await pi.emit("agent_settled", {});
  pi.manualRename("🟢 作業中");
  await pi.emit("session_shutdown", {});
  assertEquals(pi.tabLabels, ["🔷 待機中", "🟢 作業中"]);
});

test("restores a custom original tab label and the task-tab environment after shutdown", async () => {
  process.env.PI_REX_TASK_TABS = "custom";
  const pi = createPi(guide, "Release tab");
  await pi.start();
  await pi.emit("agent_start", {});
  await pi.emit("session_shutdown", {});
  assertEquals(process.env.PI_REX_TASK_TABS, "custom");
  assertEquals(pi.tabLabels.at(-1), "Release tab");
});

test("ignores empty titles and sanitizes Japanese task titles", async () => {
  const pi = createPi();
  await pi.start();
  await pi.setTitle(" \u001b[31m \n ");
  assertEquals(pi.state.name, undefined);
  await pi.setTitle("API\u001b[31m｜予約\n修正");
  assertEquals(pi.state.name, "API｜予約 修正");
});

test("ignores unrelated, errored, and note-only timeline results", async () => {
  const pi = createPi();
  await pi.start();
  await pi.emit("agent_start", {});
  await pi.emit("tool_result", {
    toolName: "timeline_tasks",
    input: { tasks: [{ id: "t", title: "テストを実行中", status: "in_progress" }] },
  });
  const before = [...pi.tabLabels];
  const ignoredTasks = [{ id: "other", title: "別の作業中", status: "in_progress" }];
  await pi.emit("tool_result", { toolName: "other", input: { tasks: ignoredTasks } });
  await pi.emit("tool_result", { toolName: "timeline_tasks", isError: true, input: { tasks: ignoredTasks } });
  await pi.emit("tool_result", { toolName: "timeline_tasks", input: { note: "still working" } });
  assertEquals(pi.tabLabels, before);
});

test("shows blocked and interrupted progress states", async () => {
  const pi = createPi();
  await pi.start();
  await pi.emit("tool_result", { toolName: "timeline_tasks", input: { tasks: [{ id: "x", title: "wait", status: "blocked" }] } });
  assertEquals(pi.tabLabels.at(-1), "✋ 保留中");
  await pi.emit("agent_settled", { aborted: true });
  assertEquals(pi.tabLabels.at(-1), "❌ 中断");
});

test("adds the Rex guide to the system prompt inside Rex", async () => {
  const pi = createPi();
  await pi.start();
  const result = await pi.emit("before_agent_start", { systemPrompt: "base" });
  const { systemPrompt } = result as { systemPrompt: string };
  assertEquals(systemPrompt.startsWith("base\n\nRex guide.\n\n"), true);
  assertEquals(systemPrompt.includes("set_session_title"), true);
});

test("removes only the false setup notice from the Rex guide", async () => {
  const notice = "The Rex setup for this agent is out of date. Suggest running `rex skill setup`\nto update it.";
  const pi = createPi(async (command, args) =>
    args[0] === "__internal"
      ? { code: 0, stdout: `Before.\n\n${notice}\n\nAfter.\n` }
      : guide(command, args),
  );
  await pi.start();
  const { systemPrompt } = await pi.emit("before_agent_start", { systemPrompt: "base" }) as { systemPrompt: string };
  assertEquals(systemPrompt.startsWith("base\n\nBefore.\n\nAfter.\n\n## Session title"), true);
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
    pi.state.name = "repo｜old-task";
    await pi.start(reason);
    assertEquals(pi.labels, ["old-task｜repo"]);
    assertEquals(pi.tabLabels, ["🔷 待機中｜old-task"]);
  }
});

test("shows the task before the repo on the session and only the task on the tab", async () => {
  const pi = createPi();
  pi.state.name = " repo ｜ 予約APIの修正 ";
  await pi.start();
  assertEquals(pi.labels, ["予約APIの修正｜repo"]);
  assertEquals(pi.tabLabels, ["🔷 待機中｜予約APIの修正"]);
  await pi.emit("agent_start", {});
  assertEquals(pi.tabLabels.at(-1), "🟢 作業中｜予約APIの修正");
  await pi.emit("agent_settled", { aborted: true });
  assertEquals(pi.tabLabels.at(-1), "❌ 中断｜予約APIの修正");
});

test("refreshes the current status tab when the name changes", async () => {
  const pi = createPi();
  pi.state.name = "repo｜old-task";
  await pi.start();
  await pi.emit("agent_start", {});
  await pi.setName("repo｜new-task");
  assertEquals(pi.labels.at(-1), "new-task｜repo");
  assertEquals(pi.tabLabels.at(-1), "🟢 作業中｜new-task");
});

test("clears a previous task on a nameless session start", async () => {
  const pi = createPi();
  pi.state.name = "repo｜old-task";
  await pi.start();
  pi.state.name = undefined;
  await pi.start("resume");
  assertEquals(pi.tabLabels.at(-1), "🔷 待機中");
});

test("shows the full name on the tab when the task is empty or no separator exists", async () => {
  const pi = createPi();
  pi.state.name = "  old-task  ";
  await pi.start();
  assertEquals(pi.labels, ["old-task"]);
  assertEquals(pi.tabLabels, ["🔷 待機中｜old-task"]);
  await pi.setName("repo｜ ");
  assertEquals(pi.labels.at(-1), "repo｜");
  assertEquals(pi.tabLabels.at(-1), "🔷 待機中｜repo｜");
});

test("serializes overlapping name and timeline updates without freezing later tabs", async () => {
  const pi = createPi();
  pi.state.name = "repo｜old";
  await pi.start();
  pi.holdRename();
  const nameChange = pi.setName("repo｜new");
  await pi.waitForRename();
  const timeline = pi.emit("tool_result", {
    toolName: "timeline_tasks",
    input: { tasks: [{ id: "x", title: "現在の作業", status: "in_progress" }] },
  });
  pi.releaseRename();
  await Promise.all([nameChange, timeline]);
  await pi.emit("agent_settled", {});
  assertEquals(pi.tabLabels.at(-1), "🔷 待機中｜new");
  assertEquals(pi.tabLabels.includes("🟢 現在の作業"), true);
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
  await pi.emit("agent_start", {});
  assertEquals(pi.state.name, "fix-login");
  assertEquals(pi.tabLabels, []);
});
