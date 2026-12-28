import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { sanitize, summarize, validateTasks } from "../lib/timeline.ts";

const TITLE_ENTRY = "rex-session-title";
const TITLE_GUIDE = `## Session title

On every user message, if the title is missing or the task changed, call
set_session_title before any other tool instead of \`rex session rename\`.
Skip greetings and follow-ups on the same task, but include short questions.
Use a concise Japanese task goal with a short repo alias, such as
CRM｜予約APIの修正. Do not include status, jj suffixes, or private text. Do not
change the title for progress on the same task or mention it in your reply.
The active timeline_tasks title appears on the tab. Keep it short, public, and in Japanese.`;

// Rex reports a current setup as outdated whenever session naming is turned off by flag.
const SETUP_NOTICE = /\n*The Rex setup for this agent is out of date\.\s+Suggest running `rex skill setup`\s+to\s+update\s+it\./;

const isRexTerminal = (ctx: ExtensionContext) =>
  Boolean(process.env.REX_BLOCK) && ctx.mode === "tui";

const lastAutoTitle = (ctx: ExtensionContext) => {
  const entry = ctx.sessionManager
    .getEntries()
    .findLast((item) => item.type === "custom" && item.customType === TITLE_ENTRY);
  return entry?.type === "custom" ? entry.data : undefined;
};

export default function rexSessionContext(pi: ExtensionAPI) {
  let guide: string | undefined;
  let priorTaskTabs: string | undefined;
  let ownedWindow: string | undefined;
  let originalWindowLabel: string | undefined;
  let lastWindowLabel: string | undefined;
  let windowRenamedByUser = false;
  let currentStatus = "🔷 待機中";
  let activeTitle: string | undefined;
  let renameQueue = Promise.resolve();
  let sessionName: string | undefined;

  const taskOf = (name: string) =>
    name.slice(name.indexOf("｜") + 1).trim() || name.trim();
  // Rex cuts off long labels, so the task comes before the repo.
  const sessionLabel = (name: string) => {
    const repo = name.slice(0, Math.max(name.indexOf("｜"), 0)).trim();
    const task = taskOf(name);
    if (!repo || task === name.trim()) return name.trim();
    return `${task}｜${repo}`;
  };
  const tabLabel = () => {
    if (activeTitle) return `🟢 ${activeTitle}`;
    if (!sessionName) return currentStatus;
    return `${currentStatus}｜${taskOf(sessionName)}`;
  };

  const runRex = async (args: string[], timeout = 5000) => {
    try {
      const result = await pi.exec("rex", args, { timeout });
      return result.code === 0 ? result.stdout.trim() : undefined;
    } catch {
      return undefined;
    }
  };
  const renameRex = (name: string) => runRex(["session", "rename", "--", name]);
  const readWindowLabel = async (windowId: string) => {
    const listing = await runRex(["window", "ls", "--json"], 1000);
    if (listing === undefined) return undefined;
    try {
      const windows = (JSON.parse(listing) as { windows?: { window_id: string; label: string }[] }).windows;
      return windows?.find((item) => item.window_id === windowId)?.label;
    } catch {
      // Missing or malformed Rex metadata must not affect Pi.
      return undefined;
    }
  };
  const renameTab = (label: string) => {
    renameQueue = renameQueue.then(async () => {
      if (!ownedWindow || windowRenamedByUser || label === lastWindowLabel) return;
      if (lastWindowLabel) {
        const currentLabel = await readWindowLabel(ownedWindow);
        if (currentLabel === undefined) return;
        if (currentLabel !== lastWindowLabel) {
          windowRenamedByUser = true;
          return;
        }
      }
      const result = await runRex(["window", "rename", "--", ownedWindow, label], 1000);
      if (result !== undefined) lastWindowLabel = label;
    });
    return renameQueue;
  };
  const rememberWindow = async () => {
    const identity = await runRex(["whoami", "--json"], 1000);
    if (!identity) return;
    try {
      const windowId = (JSON.parse(identity) as { window_id?: string }).window_id;
      if (!windowId) return;
      const label = await readWindowLabel(windowId);
      if (label === undefined) return;
      ownedWindow = windowId;
      originalWindowLabel = /^Window [a-f0-9]{8}$/i.test(label) ? "" : label;
    } catch {
      // Missing or malformed Rex metadata must not affect Pi.
    }
  };
  const registerTitleTool = () =>
    pi.registerTool({
      name: "set_session_title",
      label: "Set Session Title",
      description: "Name this Pi session and its Rex session after the current task.",
      promptSnippet: "Name the Pi and Rex session after the current task",
      parameters: Type.Object({
        title: Type.String({
          minLength: 1,
          description: "Short repo alias｜Japanese task goal, such as CRM｜予約APIの修正. Do not include status or sensitive data.",
        }),
      }),
      async execute(_toolCallId, { title }, _signal, _onUpdate, ctx) {
        const cleanTitle = sanitize(title);
        if (!cleanTitle) return { content: [{ type: "text", text: "Title ignored: empty after sanitizing." }], details: undefined };
        const current = pi.getSessionName();
        if (current && current !== lastAutoTitle(ctx)) {
          const text = `Kept "${current}" because the user chose this name.`;
          return { content: [{ type: "text", text }], details: undefined };
        }
        pi.setSessionName(cleanTitle);
        pi.appendEntry(TITLE_ENTRY, pi.getSessionName());
        return { content: [{ type: "text", text: `Title: ${cleanTitle}` }], details: undefined };
      },
    });

  pi.on("session_start", async (_event, ctx) => {
    if (!isRexTerminal(ctx)) return;
    priorTaskTabs = process.env.PI_REX_TASK_TABS;
    windowRenamedByUser = false;
    if (process.env.PI_REX_TASK_TABS !== "0") process.env.PI_REX_TASK_TABS = "1";
    currentStatus = "🔷 待機中";
    activeTitle = undefined;
    sessionName = pi.getSessionName();
    await rememberWindow();
    await renameTab(tabLabel());
    registerTitleTool();
    if (sessionName) await renameRex(sessionLabel(sessionName));
    const rexGuide = await runRex([
      "__internal",
      "session-start",
      "--agent",
      "pi",
      "--feature-session-naming=false",
    ]);
    guide = `${rexGuide?.replace(SETUP_NOTICE, "") ?? ""}\n\n${TITLE_GUIDE}`.trim();
  });

  pi.on("session_info_changed", async (event, ctx) => {
    if (!isRexTerminal(ctx)) return;
    sessionName = typeof event.name === "string" ? event.name : undefined;
    if (sessionName) await renameRex(sessionLabel(sessionName));
    await renameTab(tabLabel());
  });
  pi.on("agent_start", async (_event, ctx) => {
    if (!isRexTerminal(ctx)) return;
    currentStatus = "🟢 作業中";
    activeTitle = undefined;
    await renameTab(tabLabel());
  });
  pi.on("tool_result", async (event, ctx) => {
    if (!isRexTerminal(ctx) || event.toolName !== "timeline_tasks" || event.isError) return;
    const input = event.input as { tasks?: unknown } | undefined;
    if (!input || input.tasks === undefined) return;
    const tasks = validateTasks(input.tasks);
    if (!tasks) return;
    const status = summarize(tasks);
    activeTitle = status.active?.title;
    currentStatus = status.blocked ? "✋ 保留中" : "🟢 作業中";
    await renameTab(tabLabel());
  });
  pi.on("agent_settled", async (event, ctx) => {
    if (!isRexTerminal(ctx)) return;
    const aborted = Boolean((event as { aborted?: boolean }).aborted);
    currentStatus = aborted ? "❌ 中断" : "🔷 待機中";
    activeTitle = undefined;
    await renameTab(tabLabel());
  });
  pi.on("session_shutdown", async (_event, ctx) => {
    if (!isRexTerminal(ctx)) return;
    await renameQueue;
    if (!windowRenamedByUser && ownedWindow && lastWindowLabel && await readWindowLabel(ownedWindow) === lastWindowLabel) {
      await runRex(["window", "rename", "--", ownedWindow, originalWindowLabel ?? ""], 1000);
    }
    if (priorTaskTabs === undefined) delete process.env.PI_REX_TASK_TABS;
    else process.env.PI_REX_TASK_TABS = priorTaskTabs;
    ownedWindow = undefined;
    lastWindowLabel = undefined;
    windowRenamedByUser = false;
  });
  pi.on("before_agent_start", (event) => {
    if (!guide) return;
    return { systemPrompt: `${event.systemPrompt}\n\n${guide}` };
  });
}
