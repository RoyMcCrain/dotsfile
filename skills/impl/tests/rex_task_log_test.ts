import assert from "node:assert/strict";
import { afterAll, test } from "bun:test";
import { closeSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { chmod, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createPiDisplay, TAB_FD_ENV, tabWriterFromEnv } from "../../../scripts/rex_task_log.ts";
import { runImplEventsHelper } from "../scripts/run_impl_events.ts";
import { runPiReviewEventsHelper } from "../../parallel-review/scripts/pi_review_events.ts";

const tmpRoot = mkdtempSync(join(tmpdir(), "rex-tab-test-"));
const tempDir = (prefix: string) => mkdtempSync(join(tmpRoot, prefix));
afterAll(() => {
  rmSync(tmpRoot, { recursive: true, force: true });
});

const collect = (attempt?: number) => {
  const lines: string[] = [];
  const display = createPiDisplay({ write: (line) => lines.push(line), attempt });
  return { lines, display };
};

const textDelta = (delta: string) => ({
  type: "message_update",
  assistantMessageEvent: { type: "text_delta", delta },
});

test("display shows progress and streams assistant text line by line", () => {
  const { lines, display } = collect();
  [
    { type: "agent_start" },
    { type: "turn_start" },
    { type: "message_start", message: { role: "assistant" } },
    { type: "message_update", assistantMessageEvent: { type: "thinking_start" } },
    { type: "message_update", assistantMessageEvent: { type: "thinking_delta", delta: "more" } },
    textDelta("Hel"),
    textDelta("lo\nWor"),
    {
      type: "message_end",
      message: { role: "assistant", stopReason: "stop", content: [{ type: "text", text: "Hello\nWorld" }] },
    },
  ].forEach((record) => display.record(record));
  assert.deepEqual(lines, ["開始", "ターン開始", "応答開始", "思考中...", "│ Hello", "│ World"]);
});

const assistantEnd = (...texts: string[]) => ({
  type: "message_end",
  message: {
    role: "assistant",
    stopReason: "stop",
    content: texts.map((text) => ({ type: "text", text })),
  },
});

const tabFile = () => {
  const file = join(tempDir("tab-"), "tab.out");
  const fd = openSync(file, "w");
  return {
    env: { [TAB_FD_ENV]: String(fd) },
    close: () => {
      closeSync(fd);
      return readFileSync(file, "utf8");
    },
  };
};

test("display shows completed lines before message_end and only the unseen rest after it", () => {
  const { lines, display } = collect();
  display.record({ type: "message_start", message: { role: "assistant" } });
  display.record(textDelta("Hel"));
  display.record(textDelta("lo\nWor"));
  assert.deepEqual(lines, ["応答開始", "│ Hello"]);
  display.record(assistantEnd("Hello\nWorld"));
  assert.deepEqual(lines, ["応答開始", "│ Hello", "│ World"]);
});

test("confirmed final text replaces an unfinished streamed tail", () => {
  const { lines, display } = collect();
  display.record({ type: "message_start", message: { role: "assistant" } });
  display.record(textDelta("partial "));
  display.record(assistantEnd("review complete"));
  assert.deepEqual(lines, ["応答開始", "│ review complete"]);
});

test("confirmed text that differs from the stream is shown in full", () => {
  const { lines, display } = collect();
  display.record({ type: "message_start", message: { role: "assistant" } });
  display.record(textDelta("Hello\nWor"));
  display.record(assistantEnd("Bye\nAll"));
  assert.deepEqual(lines, ["応答開始", "│ Hello", "│ Bye", "│ All"]);
});

test("separate final text blocks stay on separate lines", () => {
  const { lines, display } = collect();
  display.record(assistantEnd("block-a", "block-b"));
  assert.deepEqual(lines, ["│ block-a", "│ block-b"]);
});

test("text blocks at different content indexes are split into lines like the final text", () => {
  const { lines, display } = collect();
  display.record({ type: "message_update", assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "A" } });
  display.record({ type: "message_update", assistantMessageEvent: { type: "text_delta", contentIndex: 1, delta: "B\nC" } });
  display.record({ type: "message_update", assistantMessageEvent: { type: "text_delta", contentIndex: 1, delta: "D" } });
  assert.deepEqual(lines, ["│ A", "│ B"]);
  display.record(assistantEnd("A", "B\nCD"));
  assert.deepEqual(lines, ["│ A", "│ B", "│ CD"]);
});

test("blank line between streamed text blocks matches the final text", () => {
  const { lines, display } = collect();
  display.record({ type: "message_update", assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "A\n" } });
  display.record({ type: "message_update", assistantMessageEvent: { type: "text_delta", contentIndex: 1, delta: "B\n" } });
  display.record(assistantEnd("A\n", "B\n"));
  assert.deepEqual(lines, ["│ A", "│ ", "│ B"]);
});

test("text deltas without a message role are shown as they arrive", () => {
  const { lines, display } = collect();
  display.record(textDelta("Hi\n"));
  assert.deepEqual(lines, ["│ Hi"]);
});

test("user messages and their text are never shown", () => {
  const canary = "CANARY-USER-TEXT";
  const { lines, display } = collect();
  display.record({ type: "message_start", message: { role: "user" } });
  display.record({ ...textDelta(`${canary}\n`), role: "user" });
  display.record({
    type: "message_update",
    message: { role: "user" },
    assistantMessageEvent: { type: "text_delta", delta: `${canary}\n` },
  });
  display.record({ type: "message_end", message: { role: "user", content: [{ type: "text", text: canary }] } });
  assert.deepEqual(lines, []);
});

test("thinking and tool call blocks are never shown as text", () => {
  const { lines, display } = collect();
  display.record({
    type: "message_end",
    message: {
      role: "assistant",
      stopReason: "stop",
      content: [
        { type: "thinking", text: "SECRET-THINK" },
        { type: "toolCall", name: "read", text: "SECRET-CALL" },
        { type: "text", text: "shown" },
      ],
    },
  });
  assert.deepEqual(lines, ["│ shown"]);
});

test("tool results report success or failure only when isError says so", () => {
  const { lines, display } = collect();
  display.record({ type: "tool_execution_end", toolName: "read", isError: false });
  display.record({ type: "tool_execution_end", toolName: "edit" });
  display.record({ type: "tool_execution_end", toolName: "write", isError: true });
  assert.deepEqual(lines, ["ツール成功: read", "ツール終了: edit", "ツール失敗: write"]);
});

test("display prints a message without deltas once and ignores agent_end", () => {
  const { lines, display } = collect();
  display.record({ type: "message_start", message: { role: "assistant" } });
  display.record({
    type: "message_end",
    message: { role: "assistant", stopReason: "stop", content: [{ type: "text", text: "Only" }] },
  });
  display.record({ type: "agent_end", messages: [{ role: "assistant", content: [{ type: "text", text: "Only" }] }] });
  assert.deepEqual(lines, ["応答開始", "│ Only"]);
});

test("display names only allowlisted tools and never shows canaries", () => {
  const canary = "CANARY-TAB-7f3a";
  const { lines, display } = collect();
  display.record({ type: "message_start", message: { role: "assistant", content: canary } });
  display.record({ type: "message_update", assistantMessageEvent: { type: "thinking_delta", delta: canary } });
  display.record({ type: "message_update", assistantMessageEvent: { type: "toolcall_delta", delta: `${canary}\n` } });
  display.record({ type: "tool_execution_start", toolName: "read", args: { path: canary } });
  display.record({ type: "tool_execution_end", toolName: "bash", isError: true, result: canary });
  display.record({ type: "tool_execution_start", toolName: canary });
  display.record({ type: "message_error", error: canary, stopReason: "error" });
  display.record({ type: "auto_retry_start", errorMessage: canary });
  display.record({ type: "custom_telemetry", note: canary });
  assert.deepEqual(lines, [
    "応答開始",
    "思考中...",
    "ツール開始: read",
    "ツール失敗: bash",
    "ツール開始: その他",
    "エラー",
    "再試行開始",
  ]);
  assert.equal(lines.join("\n").includes(canary), false);
});

test("tab output removes terminal control sequences from assistant text", () => {
  const tab = tabFile();
  const display = createPiDisplay({ write: tabWriterFromEnv(tab.env) });
  display.record({
    type: "message_end",
    message: {
      role: "assistant",
      stopReason: "stop",
      content: [{ type: "text", text: "\x1b[31mred\x1b[0m\x07 \x1b]0;title\x07done\r" }],
    },
  });
  assert.equal(tab.close(), "\r\x1b[2K│ red done\n");
});

test("display prefixes review lines with the attempt number", () => {
  const { lines, display } = collect(2);
  display.record({ type: "agent_start" });
  display.record({
    type: "message_end",
    message: { role: "assistant", stopReason: "error", content: [] },
  });
  assert.deepEqual(lines, ["試行2: 開始", "試行2: 応答失敗（エラー）"]);
});

test("tabWriterFromEnv writes one terminal-safe line per call to the tab fd", () => {
  const file = join(tempDir("tab-"), "tab.out");
  const fd = openSync(file, "w");
  try {
    tabWriterFromEnv({ [TAB_FD_ENV]: String(fd) })!("a\x1b[31mb\x07");
  } finally {
    closeSync(fd);
  }
  assert.equal(readFileSync(file, "utf8"), "\r\x1b[2Kab\n");
});

test("tabWriterFromEnv is undefined without a valid tab fd and ignores a closed one", () => {
  const closed = openSync(join(tempDir("closed-"), "closed"), "w");
  closeSync(closed);
  assert.equal(tabWriterFromEnv({}), undefined);
  assert.equal(tabWriterFromEnv({ [TAB_FD_ENV]: "2" }), undefined);
  assert.doesNotThrow(() => tabWriterFromEnv({ [TAB_FD_ENV]: String(closed) })!("x"));
});

const captureStdout = async (run: () => Promise<number>) => {
  const original = process.stdout.write;
  process.stdout.write = ((_data: unknown, encoding?: unknown, callback?: unknown) => {
    const done = typeof encoding === "function" ? encoding : callback;
    if (typeof done === "function") done();
    return true;
  }) as typeof process.stdout.write;
  try {
    return await run();
  } finally {
    process.stdout.write = original;
  }
};

const withTabFd = async (run: (tabFile: string) => Promise<number>) => {
  const tabFile = join(tempDir("tab-fd-"), "tab.out");
  const fd = openSync(tabFile, "w");
  const previous = process.env[TAB_FD_ENV];
  process.env[TAB_FD_ENV] = String(fd);
  try {
    const code = await captureStdout(() => run(tabFile));
    return { code, tab: readFileSync(tabFile, "utf8") };
  } finally {
    if (previous === undefined) delete process.env[TAB_FD_ENV];
    else process.env[TAB_FD_ENV] = previous;
    closeSync(fd);
  }
};

test("impl events helper shows Pi progress on the tab without canaries", async () => {
  const canary = "CANARY-IMPL-TAB-19d2";
  const root = tempDir("impl-tab-");
  const fakePi = join(root, "pi.sh");
  await writeFile(
    fakePi,
    `#!/usr/bin/env bash
printf '%s\\n' '{"type":"agent_start"}' '{"type":"message_start","message":{"role":"assistant"}}' \\
  '{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"${canary}"}}' \\
  '{"type":"message_end","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"TAB-TEXT"}]}}' \\
  '{"type":"agent_settled","aborted":false}'
`,
  );
  await chmod(fakePi, 0o755);
  const prompt = join(root, "prompt.md");
  const system = join(root, "system.md");
  await writeFile(prompt, "task\n");
  await writeFile(system, "system\n");
  const { code, tab } = await withTabFd(() =>
    runImplEventsHelper({
      runsRoot: join(root, "runs"),
      role: "impl.default",
      resolvedModel: "provider/model:high",
      promptPath: prompt,
      systemPromptPath: system,
      repositoryPath: root,
      command: [fakePi],
    })
  );
  assert.equal(code, 0);
  assert.equal(tab, "\r\x1b[2K開始\n\r\x1b[2K応答開始\n\r\x1b[2K思考中...\n\r\x1b[2K│ TAB-TEXT\n");
});

test("review events helper prefixes tab lines with its attempt number", async () => {
  const root = tempDir("review-tab-");
  const eventsLog = join(root, "run.events.jsonl");
  writeFileSync(eventsLog, "", { mode: 0o600 });
  const fakePi = join(root, "pi.sh");
  await writeFile(
    fakePi,
    `#!/usr/bin/env bash
printf '%s\\n' '{"type":"message_start","message":{"role":"assistant"}}' \\
  '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"partial "}}' \\
  '{"type":"message_end","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"review complete"}]}}'
`,
  );
  await chmod(fakePi, 0o755);
  const { code, tab } = await withTabFd(() =>
    runPiReviewEventsHelper({ eventsLog, attempt: 2, command: [fakePi] })
  );
  assert.equal(code, 0);
  assert.equal(tab, "\r\x1b[2K試行2: 応答開始\n\r\x1b[2K試行2: │ review complete\n");
});
