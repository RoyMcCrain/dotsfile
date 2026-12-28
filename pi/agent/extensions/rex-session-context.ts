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
  const renameTab = async (label: string) => {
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
    await rememberWindow();
    await renameTab("待機中");
    registerTitleTool();
    const name = pi.getSessionName();
    if (name) await renameRex(name);
    const rexGuide = await runRex([
      "__internal",
      "session-start",
      "--agent",
      "pi",
      "--feature-session-naming=false",
    ]);
    guide = `${rexGuide ?? ""}\n\n${TITLE_GUIDE}`.trim();
  });

  pi.on("session_info_changed", async (event, ctx) => {
    if (!event.name || !isRexTerminal(ctx)) return;
    await renameRex(event.name);
  });
  pi.on("agent_start", async (_event, ctx) => {
    if (isRexTerminal(ctx)) await renameTab("作業中");
  });
  pi.on("tool_result", async (event, ctx) => {
    if (!isRexTerminal(ctx) || event.toolName !== "timeline_tasks" || event.isError) return;
    const input = event.input as { tasks?: unknown } | undefined;
    if (!input || input.tasks === undefined) return;
    const tasks = validateTasks(input.tasks);
    if (!tasks) return;
    const status = summarize(tasks);
    const label = status.active?.title ?? (status.blocked ? "保留中" : "作業中");
    await renameTab(label);
  });
  pi.on("agent_settled", async (event, ctx) => {
    if (!isRexTerminal(ctx)) return;
    const aborted = Boolean((event as { aborted?: boolean }).aborted);
    await renameTab(aborted ? "中断" : "待機中");
  });
  pi.on("session_shutdown", async (_event, ctx) => {
    if (!isRexTerminal(ctx)) return;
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
