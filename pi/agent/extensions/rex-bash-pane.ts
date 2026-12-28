import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { appendFileSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stripVTControlCharacters } from "node:util";

const EXEC_TIMEOUT = 5000;
const OPEN_FAILED = "Bash 出力のペインを開けませんでした。ペイン表示を無効にしました。/bash-pane で再度有効にできます。";
// Control characters except tab; \r and \n are already removed by the time this runs.
const CONTROL = /[\u0000-\u0008\u000a-\u001f\u007f-\u009f]/g;

interface Mirror {
  dir: string;
  path: string;
  pane: Promise<string | undefined>;
}

interface Call {
  id: number;
  path: string;
  // Absolute index of the next line to write.
  written: number;
  // Unfinished last line, written when the call ends; undefined until output arrives.
  held?: string;
}

const isRexTerminal = (ctx: ExtensionContext) =>
  Boolean(process.env.REX_BLOCK) && ctx.mode === "tui";

const cleanLine = (raw: string) => {
  const plain = stripVTControlCharacters(raw);
  // Trailing \r is a line ending; a \r in the middle means a progress bar redrew the line.
  const trimmed = plain.endsWith("\r") ? plain.slice(0, -1) : plain;
  return trimmed.slice(trimmed.lastIndexOf("\r") + 1).replace(CONTROL, "");
};

// --shell=none keeps login shell messages out of the pane.
const splitArgs = (path: string) => [
  "split", "-b", process.env.REX_BLOCK ?? "", "--split=below", "--ratio", "30", "--focus=false",
  "--label", "Bash", "--shell=none", "--json", "--", "tail", "-n", "+1", "-F", path,
];

const parseBlockId = (stdout: string) => {
  try {
    const [id] = (JSON.parse(stdout) as { block_ids?: unknown[] }).block_ids ?? [];
    return typeof id === "string" && id ? id : undefined;
  } catch {
    return undefined;
  }
};

// `text` from Pi is the whole output so far, or only its last lines when truncated.
const readNewLines = (call: Call, text: string, totalLines: number | undefined) => {
  const lines = text.split("\n");
  const first = totalLines === undefined ? 0 : Math.max(0, totalLines - lines.length);
  const gap = first - call.written;
  const out = gap > 0 ? [`… ${gap}行省略`] : [];
  const fresh = lines.slice(Math.max(0, call.written - first), -1).map(cleanLine);
  call.written = first + lines.length - 1;
  call.held = lines.at(-1);
  return [...out, ...fresh];
};

// Failures before the shell starts send no updates, so only the result explains them.
const readLastLines = (call: Call, resultText: string | undefined) => {
  const text = call.held ?? resultText;
  return text ? text.split("\n").map(cleanLine) : [];
};

const writeCall = (call: Call, lines: string[]) => {
  if (lines.length === 0) return;
  try {
    appendFileSync(call.path, lines.map((line) => `[${call.id}] ${line}\n`).join(""));
  } catch {
    // The log can disappear during shutdown; a failed write must not affect bash.
  }
};

const removeLog = (dir: string) => {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch {
    // Leftover temp files are harmless; bash must not fail on cleanup.
  }
};

export default function rexBashPane(pi: ExtensionAPI) {
  let enabled = process.env.PI_REX_BASH_PANE !== "0";
  let mirror: Mirror | undefined;
  let lastId = 0;
  const calls = new Map<string, Call>();

  const requestPane = async (path: string) => {
    try {
      const result = await pi.exec("rex", splitArgs(path), { timeout: EXEC_TIMEOUT });
      return result.code === 0 ? parseBlockId(result.stdout) : undefined;
    } catch {
      return undefined;
    }
  };

  const failOpen = (ctx: ExtensionContext) => {
    enabled = false;
    const current = mirror;
    mirror = undefined;
    calls.clear();
    if (current) removeLog(current.dir);
    ctx.ui.notify(OPEN_FAILED, "warning");
  };

  const openPane = async (path: string, ctx: ExtensionContext) => {
    const id = await requestPane(path);
    // A mirror stopped while opening must not warn or touch the current mirror.
    if (id === undefined && mirror?.path === path) failOpen(ctx);
    return id;
  };

  const startMirror = (ctx: ExtensionContext) => {
    try {
      const dir = mkdtempSync(join(tmpdir(), "rex-bash-pane-"));
      const path = join(dir, "output.log");
      writeFileSync(path, "", { mode: 0o600 });
      mirror = { dir, path, pane: openPane(path, ctx) };
    } catch {
      enabled = false;
      ctx.ui.notify(OPEN_FAILED, "warning");
    }
    return mirror?.path;
  };

  const closePane = async (id: string) => {
    try {
      await pi.exec("rex", ["block", "close", id], { timeout: EXEC_TIMEOUT });
    } catch {
      // Closing is best effort; the pane exits when its tail process ends.
    }
  };

  const stopMirror = async () => {
    const current = mirror;
    mirror = undefined;
    calls.clear();
    if (!current) return;
    const id = await current.pane;
    if (id) await closePane(id);
    removeLog(current.dir);
  };

  pi.on("tool_execution_start", (event, ctx) => {
    if (!enabled || !isRexTerminal(ctx) || event.toolName !== "bash") return;
    const path = mirror?.path ?? startMirror(ctx);
    if (!path) return;
    const call: Call = { id: ++lastId, path, written: 0 };
    calls.set(event.toolCallId, call);
    const command = typeof event.args?.command === "string" ? event.args.command : "";
    // A \r must stay visible: treating it as a redraw would hide part of the command.
    const [first = "", ...rest] = command.replaceAll("\r", "\\r").split("\n").map(cleanLine);
    writeCall(call, [`$ ${first}`, ...rest]);
  });

  pi.on("tool_execution_update", (event) => {
    const call = calls.get(event.toolCallId);
    const text = event.partialResult?.content?.[0]?.text;
    if (!call || event.toolName !== "bash" || typeof text !== "string") return;
    const totalLines = event.partialResult.details?.truncation?.totalLines;
    writeCall(call, readNewLines(call, text, totalLines));
  });

  pi.on("tool_execution_end", (event) => {
    const call = calls.get(event.toolCallId);
    if (!call || event.toolName !== "bash") return;
    calls.delete(event.toolCallId);
    const { durationMs } = event as typeof event & { durationMs?: number };
    const mark = event.isError ? "✗" : "✓";
    const time = typeof durationMs === "number" ? ` ${(durationMs / 1000).toFixed(1)}s` : "";
    writeCall(call, [...readLastLines(call, event.result?.content?.[0]?.text), `${mark}${time}`]);
  });

  pi.on("session_shutdown", async () => {
    await stopMirror();
  });

  pi.registerCommand("bash-pane", {
    description: "Toggle the Rex pane that mirrors bash output",
    handler: async (_args, ctx) => {
      if (!ctx.hasUI) return;
      if (!isRexTerminal(ctx)) {
        ctx.ui.notify("/bash-pane には Rex が必要です。", "warning");
        return;
      }
      enabled = !enabled;
      if (enabled) {
        ctx.ui.notify("Bash 出力のペインを有効にしました。次の bash 実行で開きます。", "info");
        return;
      }
      await stopMirror();
      ctx.ui.notify("Bash 出力のペインを無効にしました。", "info");
    },
  });
}
