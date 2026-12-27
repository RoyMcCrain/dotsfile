import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const TITLE_ENTRY = "rex-session-title";

// In the prompt's tail rather than promptGuidelines, where the model overlooked it.
const TITLE_GUIDE = `## Session title

On every user message, first compare the task with the current session title.
If there is no title yet, or the user moved to a different task, call
set_session_title before any other tool, without waiting for the user to ask.
This includes short questions and read-only tasks. Skip it for greetings and for
follow-ups on the same task. Use it instead of \`rex session rename\`.
Do not mention the title in your reply.`;

// Child Pi processes inherit REX_BLOCK and must not rename the user's session.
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

  const runRex = async (args: string[]) => {
    try {
      const result = await pi.exec("rex", args, { timeout: 5000 });
      return result.code === 0 ? result.stdout.trim() : "";
    } catch {
      // Pi must keep working when rex is unavailable.
      return "";
    }
  };

  const renameRex = (name: string) => runRex(["session", "rename", "--", name]);

  const registerTitleTool = () =>
    pi.registerTool({
      name: "set_session_title",
      label: "Set Session Title",
      description: "Name this Pi session and its Rex session after the current task.",
      promptSnippet: "Name the Pi and Rex session after the current task",
      parameters: Type.Object({
        title: Type.String({
          minLength: 1,
          description: "Two to four lowercase words joined by hyphens, such as fix-login-redirect",
        }),
      }),
      async execute(_toolCallId, { title }, _signal, _onUpdate, ctx) {
        const current = pi.getSessionName();
        if (current && current !== lastAutoTitle(ctx)) {
          const text = `Kept "${current}" because the user chose this name.`;
          return { content: [{ type: "text", text }], details: undefined };
        }
        pi.setSessionName(title);
        pi.appendEntry(TITLE_ENTRY, pi.getSessionName());
        return { content: [{ type: "text", text: `Title: ${title}` }], details: undefined };
      },
    });

  pi.on("session_start", async (_event, ctx) => {
    if (!isRexTerminal(ctx)) return;
    registerTitleTool();
    const name = pi.getSessionName();
    if (name) await renameRex(name);
    // Pi has no command hooks, so `rex skill setup` cannot install its SessionStart hook here.
    // Rex's own naming guide is off because set_session_title replaces it.
    const rexGuide = await runRex([
      "__internal",
      "session-start",
      "--agent",
      "pi",
      "--feature-session-naming=false",
    ]);
    guide = `${rexGuide}\n\n${TITLE_GUIDE}`.trim();
  });

  pi.on("session_info_changed", async (event, ctx) => {
    if (!event.name || !isRexTerminal(ctx)) return;
    await renameRex(event.name);
  });

  pi.on("before_agent_start", (event) => {
    if (!guide) return;
    return { systemPrompt: `${event.systemPrompt}\n\n${guide}` };
  });
}
