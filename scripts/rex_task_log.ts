/**
 * Readable Pi progress for Rex task tabs. Lines go to the tab fd that
 * rex_task_tab.ts passes in REX_TASK_LOG_FD. Writes are best effort.
 * Display uses parsed Pi records only; it never returns or logs raw data.
 */

import { writeSync } from "node:fs";

export const TAB_FD_ENV = "REX_TASK_LOG_FD";

const TERMINAL_CONTROL =
  /\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-_]|[\x00-\x08\x0b-\x1f\x7f-\x9f]/g;

export const cleanTerminalText = (text: string) => text.replace(TERMINAL_CONTROL, "");

export const tabWriterFromEnv = (
  env: NodeJS.ProcessEnv = process.env,
): ((line: string) => void) | undefined => {
  const fd = Number(env[TAB_FD_ENV]);
  if (!Number.isInteger(fd) || fd < 3) return undefined;
  return (line) => {
    try {
      writeSync(fd, `\r\x1b[2K${cleanTerminalText(line)}\n`);
    } catch {
      /* best effort: a closed tab must not stop the run */
    }
  };
};

type Rec = Record<string, unknown>;

const asRecord = (value: unknown): Rec | undefined =>
  value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Rec)
    : undefined;

const asString = (value: unknown) => (typeof value === "string" ? value : undefined);

const asNumber = (value: unknown) => (typeof value === "number" ? value : undefined);

const SHOWN_TOOLS = new Set(["read", "bash", "edit", "write", "grep", "find", "ls"]);

const FAILED_STOP_LABELS = new Map([
  ["error", "応答失敗（エラー）"],
  ["aborted", "応答中断"],
]);

const TOOL_RESULT_LABELS = new Map<unknown, string>([
  [true, "失敗"],
  [false, "成功"],
]);

// streamed: all text deltas so far. shownLen: the part of streamed already shown as complete lines. blockIndex: contentIndex of the last text delta.
type MessageView = { thinkingShown: boolean; streamed: string; shownLen: number; blockIndex?: number };

const freshMessage = (): MessageView => ({ thinkingShown: false, streamed: "", shownLen: 0 });

const isAssistant = (record: Rec) => asRecord(record.message)?.role === "assistant";

const isNonAssistantMessage = (record: Rec) => {
  const role = asRecord(record.message)?.role ?? record.role;
  return role !== undefined && role !== "assistant";
};

const toolName = (record: Rec) => {
  const name = asString(record.toolName);
  return name !== undefined && SHOWN_TOOLS.has(name) ? name : "その他";
};

const assistantText = (content: unknown) => {
  if (!Array.isArray(content)) return "";
  const texts: string[] = [];
  for (const block of content) {
    const record = asRecord(block);
    const text = asString(record?.text);
    if (record?.type === "text" && text !== undefined) texts.push(text);
  }
  return texts.join("\n");
};

// Text of the confirmed message that is not shown yet. Falls back to the stream when no text is confirmed.
const unseenText = (confirmed: string, view: MessageView) => {
  if (confirmed === "") return view.streamed.slice(view.shownLen);
  const shown = view.streamed.slice(0, view.shownLen);
  return confirmed.startsWith(shown) ? confirmed.slice(shown.length) : confirmed;
};

export type PiDisplay = { record: (parsed: unknown) => void };

export const createPiDisplay = (options: {
  write?: (line: string) => void;
  attempt?: number;
}): PiDisplay => {
  const write = options.write;
  if (write === undefined) return { record: () => {} };
  const prefix = options.attempt === undefined ? "" : `試行${options.attempt}: `;
  let current = freshMessage();

  const show = (text: string) => write(`${prefix}${text}`);
  const showBody = (line: string) => show(`│ ${line}`);

  // Shows complete lines as assistant body. A trailing newline ends the last line and is not shown as an empty line.
  const showLines = (text: string) => {
    const lines = text.split("\n");
    if (lines[lines.length - 1] === "") lines.pop();
    for (const line of lines) showBody(line);
  };

  // Text blocks are joined with "\n" like the confirmed text. Only the new delta is searched for a newline.
  const onTextDelta = (event: Rec | undefined) => {
    const index = asNumber(event?.contentIndex);
    const newBlock = index !== undefined && current.blockIndex !== undefined && index !== current.blockIndex;
    if (index !== undefined) current.blockIndex = index;
    const delta = `${newBlock ? "\n" : ""}${asString(event?.delta) ?? ""}`;
    const start = current.streamed.length;
    current.streamed += delta;
    const newline = delta.lastIndexOf("\n");
    if (newline === -1) return;
    const end = start + newline + 1;
    showLines(current.streamed.slice(current.shownLen, end));
    current.shownLen = end;
  };

  const onMessageUpdate = (record: Rec) => {
    if (isNonAssistantMessage(record)) return;
    const event = asRecord(record.assistantMessageEvent);
    const type = asString(event?.type);
    if (type === "thinking_start" || type === "thinking_delta") {
      if (current.thinkingShown) return;
      current.thinkingShown = true;
      show("思考中...");
      return;
    }
    if (type === "text_delta") onTextDelta(event);
  };

  const onAssistantEnd = (record: Rec) => {
    const message = asRecord(record.message) ?? {};
    showLines(unseenText(assistantText(message.content), current));
    const label = FAILED_STOP_LABELS.get(asString(message.stopReason) ?? "");
    if (label !== undefined) show(label);
    current = freshMessage();
  };

  const handlers = new Map<string, (record: Rec) => void>([
    ["agent_start", () => show("開始")],
    ["turn_start", () => show("ターン開始")],
    ["message_start", (record) => {
      if (!isAssistant(record)) return;
      current = freshMessage();
      show("応答開始");
    }],
    ["message_update", onMessageUpdate],
    ["message_end", (record) => {
      if (isAssistant(record)) onAssistantEnd(record);
    }],
    ["tool_execution_start", (record) => show(`ツール開始: ${toolName(record)}`)],
    [
      "tool_execution_end",
      (record) => show(`ツール${TOOL_RESULT_LABELS.get(record.isError) ?? "終了"}: ${toolName(record)}`),
    ],
    ["auto_retry_start", () => show("再試行開始")],
    ["message_error", () => show("エラー")],
  ]);

  const record = (parsed: unknown) => {
    const value = asRecord(parsed);
    const type = asString(value?.type);
    if (value === undefined || type === undefined) return;
    handlers.get(type)?.(value);
  };
  return { record };
};
