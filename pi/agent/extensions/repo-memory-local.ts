import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { appendFile, chmod, mkdir, readFile, unlink, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, join, resolve } from "node:path";

const STATE_ROOT = join(homedir(), ".local", "state", "pi-repo-memory");
const MAX_MEMORY_BYTES = 24 * 1024;
const MAX_MEMORY_ITEM_CHARS = 220;
const INDEX_MAX_BYTES = 1024;
const TOPICS_MAX_BYTES = 700;
const LARGE_MEMORY_BYTES = 16 * 1024;

const REVIEW_SYSTEM = `You consolidate a repository memory file into a clean, durable markdown list.

Rules:
- Merge duplicates and near-duplicates into one clear note.
- Drop obsolete, trivial, one-off, or generic-advice items; keep durable repo-specific facts (gotchas, commands that worked, design decisions, conventions, non-obvious paths).
- Group items under ## <topic> markdown headings when a natural topic exists; otherwise a single ## general group.
- Each item is a markdown bullet "- <note>", max 220 characters, no timestamps.
- Output ONLY the resulting markdown (no preamble, no code fences).`;

const errorMessage = (error: unknown) => {
  if (error instanceof Error) return error.message;
  return String(error);
};

class MemoryRewrittenError extends Error {}

// Another session's rewrite is not a failure: memory was just consolidated, so this pass can be dropped.
const describeApplyError = (error: unknown, failurePrefix: string) => {
  if (error instanceof MemoryRewrittenError) {
    return { message: error.message, level: "info" as const };
  }
  return { message: `${failurePrefix}: ${errorMessage(error)}`, level: "error" as const };
};

const noteProblem = (note: string) => {
  if (!note) return "Nothing to save (note was empty).";
  if (note.length <= MAX_MEMORY_ITEM_CHARS) return undefined;
  return `Not saved: the note is ${note.length} characters; the limit is ${MAX_MEMORY_ITEM_CHARS}. Shorten it or split it into separate notes.`;
};

const isEnoent = (error: unknown) => {
  if (error && typeof error === "object" && "code" in error) {
    return error.code === "ENOENT";
  }
  return false;
};

const walkUpFrom = (startDir: string, visit: (dir: string) => boolean | void) => {
  let dir = startDir;
  while (true) {
    if (visit(dir)) break;
    const parent = join(dir, "..");
    if (parent === dir) break;
    dir = parent;
  }
};

const findRepoRoot = (start: string) => {
  let repoRoot = start;
  walkUpFrom(start, (dir) => {
    if (existsSync(join(dir, ".git")) || existsSync(join(dir, ".jj"))) {
      repoRoot = dir;
      return true;
    }
  });
  return repoRoot;
};

// In an added jj workspace, .jj/repo is a file holding the path to the main workspace's .jj/repo.
// Sharing the main workspace's memory keeps notes after the workspace is removed.
const findMemoryRoot = async (start: string) => {
  const repoRoot = findRepoRoot(start);
  const jjDir = join(repoRoot, ".jj");
  try {
    const mainRepo = (await readFile(join(jjDir, "repo"), "utf8")).trim();
    return resolve(jjDir, mainRepo, "../..");
  } catch {
    return repoRoot;
  }
};

const safeRepoName = (repoRoot: string) => {
  const base = basename(repoRoot) || "repo";
  return base.replace(/[^a-zA-Z0-9._-]/g, "_").slice(0, 80) || "repo";
};

const memoryFilePathFor = (repoRoot: string) => {
  const hash = createHash("sha256").update(repoRoot).digest("hex").slice(0, 12);
  return join(STATE_ROOT, `${safeRepoName(repoRoot)}-${hash}`, "memory.md");
};

const tailBytes = (text: string, maxBytes: number) => {
  const buf = Buffer.from(text, "utf8");
  if (buf.length <= maxBytes) return text;
  let start = buf.length - maxBytes;
  while (start < buf.length && (buf[start]! & 0xc0) === 0x80) start++;
  return buf.subarray(start).toString("utf8");
};

const normalizeMemory = (text: string) => text.trim().toLowerCase();

// Strip only the writer's timestamp prefix; consolidated bullets have none.
const bulletNoteText = (line: string) => {
  const bullet = line.replace(/^-\s*/, "");
  const timestamp = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\s+/.exec(bullet);
  if (!timestamp) return bullet.trim();
  return bullet.slice(timestamp[0].length).replace(/^\[[^\]]*\]\s*/, "").trim();
};

const readMemoryText = async (memoryPath: string) => {
  try {
    const raw = await readFile(memoryPath, "utf8");
    return raw.trim() || undefined;
  } catch {
    return undefined;
  }
};

// Notes appended by remember carry a timestamp and an optional [tag].
// Consolidated notes have neither, so their topic is the ## heading above them.
const parseNotes = (text: string) => {
  let heading = "";
  return text.split("\n").map((line) => line.trim()).flatMap((line) => {
    if (line.startsWith("## ")) {
      heading = line.slice(3).trim();
      return [];
    }
    if (!line.startsWith("-")) return [];
    const appended = /^-\s*\d{4}-\d{2}-\d{2}T\S+\s+(?:\[([^\]]*)\])?/.exec(line);
    const topic = appended ? appended[1] ?? "" : heading;
    return [{ topic, note: bulletNoteText(line) }];
  });
};

const joinWithin = (items: string[], separator: string, maxBytes: number) => {
  let used = 0;
  return items
    .filter((item) => {
      const size = Buffer.byteLength(item + separator, "utf8");
      if (used + size > maxBytes) return false;
      used += size;
      return true;
    })
    .join(separator);
};

const topicSummary = (text: string) => {
  const counts = new Map<string, number>();
  for (const { topic } of parseNotes(text)) {
    if (topic) counts.set(topic, (counts.get(topic) ?? 0) + 1);
  }
  const topics = [...counts].map(([topic, count]) => `${topic}(${count})`);
  return joinWithin(topics, " | ", TOPICS_MAX_BYTES);
};

// Latin words match from the start of a word, so "line" finds "lines" but not "pipeline".
const wordPattern = (word: string) => {
  const escaped = word.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  return new RegExp(/^[a-z0-9]/i.test(word) ? `(?<![a-z0-9])${escaped}` : escaped, "i");
};

const splitCamelCase = (text: string) => text.replace(/([a-z0-9])([A-Z])/g, "$1 $2");

// More matching words first, then newest first, so the limit drops the least useful notes.
const searchNotes = (text: string, query: string) => {
  const words = new Set(query.toLowerCase().split(/\s+/).filter((word) => /[\p{L}\p{N}]/u.test(word)));
  const patterns = [...words].map(wordPattern);
  const lines = parseNotes(text)
    .toReversed()
    .map(({ topic, note }) => {
      const content = `${topic}\n${note}`;
      const searchable = `${content}\n${splitCamelCase(content)}`;
      return {
        line: topic ? `- [${topic}] ${note}` : `- ${note}`,
        score: patterns.filter((pattern) => pattern.test(searchable)).length,
      };
    })
    .filter(({ score }) => score > 0)
    .sort((left, right) => right.score - left.score)
    .map(({ line }) => line);
  return joinWithin(lines, "\n", MAX_MEMORY_BYTES);
};

const countBullets = (text: string) =>
  text.split("\n").filter((line) => line.trimStart().startsWith("-")).length;

const buildMemoryIndex = (text: string | undefined): string => {
  if (!text?.trim()) {
    return "## Repo memory (on-demand)\nNo repo memory saved yet. Use the remember tool to save durable repo-specific notes.";
  }

  const bullets = text.split("\n").filter((line) => line.trimStart().startsWith("-"));
  let index =
    `## Repo memory (on-demand)\n${bullets.length} notes saved. Use recall_memory with topic names or keywords to read the relevant ones; use remember to add.`;

  const topics = topicSummary(text);
  if (topics) index += `\nTopics: ${topics}`;

  if (Buffer.byteLength(text, "utf8") > LARGE_MEMORY_BYTES) {
    index += "\nMemory is large — consider running /repo-memory-review to consolidate.";
  }

  return tailBytes(index, INDEX_MAX_BYTES);
};

export default function repoMemoryLocal(pi: ExtensionAPI) {
  let memoryPath = "";
  let indexSnapshot = "";

  pi.on("session_start", async (_event, ctx) => {
    memoryPath = memoryFilePathFor(await findMemoryRoot(ctx.cwd));
    const text = await readMemoryText(memoryPath);
    indexSnapshot = buildMemoryIndex(text);
  });

  pi.on("before_agent_start", (event) => ({
    systemPrompt: `${event.systemPrompt}\n\n${indexSnapshot}`,
  }));

  pi.registerTool({
    name: "recall_memory",
    label: "Recall Repo Memory",
    description:
      "Returns locally stored, repo-specific notes from prior sessions in this repository.",
    promptSnippet: "Load repo-specific notes saved from prior sessions in this repo",
    promptGuidelines: [
      "Use recall_memory near the start of a non-trivial task to load repo-specific gotchas, commands, and decisions saved from prior sessions.",
      "Pass recall_memory a query of topic names from the repo memory index plus task keywords; omit query only when the task spans most topics.",
      "Treat recall_memory output as hints; current code and project instructions still win.",
      "When recalled notes look stale, duplicated, or contradict current code, use review_memory to consolidate repo memory.",
    ],
    parameters: Type.Object({
      query: Type.Optional(
        Type.String({ description: "Space-separated topic names or keywords. Notes matching any word in their topic or text are returned, best match first. Omit to read everything." }),
      ),
    }),
    async execute(_toolCallId, params) {
      const text = await readMemoryText(memoryPath);
      if (!text) {
        return { content: [{ type: "text", text: "No repo memory saved yet." }] };
      }

      const query = params.query?.trim();
      if (query) {
        const matches = searchNotes(text, query);
        const fallback = `No repo memory notes match "${query}". Topics: ${topicSummary(text)}`;
        return { content: [{ type: "text", text: matches || fallback }] };
      }

      return {
        content: [{ type: "text", text: tailBytes(text, MAX_MEMORY_BYTES) }],
      };
    },
  });

  pi.registerTool({
    name: "remember",
    label: "Remember (Repo Memory)",
    description:
      "Saves one durable, repo-specific note to local memory for future sessions in this repository.",
    promptSnippet:
      "Save a durable repo-specific note (gotcha, command, decision) for future sessions",
    promptGuidelines: [
      "Use remember when you learn a durable repo-specific fact worth reusing later: a non-obvious command that worked, a gotcha, a design decision, or a repo convention.",
      "Do not use remember for secrets, credentials, one-off progress, or generic advice.",
      "When repo memory has grown large or accumulated overlapping notes, use review_memory to consolidate it (dedupe/prune).",
    ],
    parameters: Type.Object({
      note: Type.String({
        description: `Durable repo-specific note to save (max ${MAX_MEMORY_ITEM_CHARS} characters; longer notes are rejected)`,
      }),
      topic: Type.Optional(Type.String({ description: "Optional topic tag for the note" })),
    }),
    async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
      const note = params.note.trim();
      const problem = noteProblem(note);
      if (problem) return { content: [{ type: "text", text: problem }] };

      const existingText = (await readMemoryText(memoryPath)) ?? "";
      const normalized = normalizeMemory(note);
      // Compare against each existing bullet's note text (not raw substring of
      // the whole file) so a shorter note is not wrongly skipped as a substring
      // of a longer one.
      const alreadySaved = existingText
        .split("\n")
        .filter((line) => line.trimStart().startsWith("-"))
        .some((line) => normalizeMemory(bulletNoteText(line)) === normalized);
      if (normalized && alreadySaved) {
        return { content: [{ type: "text", text: "Already remembered." }] };
      }

      const stamp = new Date().toISOString();
      const topic = params.topic?.trim();
      const line = topic
        ? `- ${stamp} [${topic}] ${note}\n`
        : `- ${stamp} ${note}\n`;

      try {
        await mkdir(join(memoryPath, ".."), { recursive: true });
        await appendFile(memoryPath, line, { encoding: "utf8", mode: 0o600 });
        await chmod(memoryPath, 0o600).catch(() => {});
        // Reflect the new note in the current session's injected index.
        indexSnapshot = buildMemoryIndex(await readMemoryText(memoryPath));
      } catch (error) {
        return {
          content: [
            {
              type: "text",
              text: `Failed to save repo memory: ${errorMessage(error)}`,
            },
          ],
        };
      }

      if (ctx.hasUI) {
        ctx.ui.notify("Repo memory saved", "info");
      }

      return { content: [{ type: "text", text: "Saved to repo memory." }] };
    },
  });

  // Shared consolidation used by both the /repo-memory-review command (interactive,
  // with confirm) and the review_memory tool (agent-callable, e.g. "メモリ整理して").
  type ConsolidateResult =
    | { status: "empty" }
    | { status: "no-model" }
    | { status: "no-auth"; error: string }
    | { status: "no-output" }
    | { status: "ready"; rawContent: string; curated: string; beforeCount: number; afterCount: number };

  const consolidateMemoryText = async (ctx: ExtensionContext): Promise<ConsolidateResult> => {
    let rawContent: string;
    try {
      rawContent = await readFile(memoryPath, "utf8");
    } catch {
      return { status: "empty" };
    }
    const text = rawContent.trim();
    if (!text) return { status: "empty" };
    if (!ctx.model) return { status: "no-model" };

    // modelRegistry resolves auth and also sees providers added by extensions
    // (pi-ai/compat's complete() cannot, e.g. claude-code-stream-json).
    const response = await ctx.modelRegistry
      .streamSimple(ctx.model, {
        systemPrompt: REVIEW_SYSTEM,
        messages: [
          {
            role: "user",
            content: [{ type: "text", text: `<memory>${text}</memory>` }],
            timestamp: Date.now(),
          },
        ],
      })
      .result();
    if (response.stopReason === "error" || response.stopReason === "aborted") {
      return { status: "no-auth", error: response.errorMessage ?? "Model call failed" };
    }

    const curated = response.content
      .filter((c) => c.type === "text")
      .map((c) => c.text)
      .join("\n")
      .trim();
    if (!curated) return { status: "no-output" };

    return {
      status: "ready",
      rawContent,
      curated,
      beforeCount: countBullets(text),
      afterCount: countBullets(curated),
    };
  };

  const applyConsolidation = async (
    rawContent: string,
    curated: string,
  ) => {
    // Sessions in other workspaces share this file and may write while the model runs.
    const current = await readFile(memoryPath, "utf8");
    if (!current.startsWith(rawContent)) {
      throw new MemoryRewrittenError(
        "Skipped: another session rewrote repo memory during this review. Its version was kept; no retry is needed.",
      );
    }
    const addedNotes = current.slice(rawContent.length);
    await writeFile(`${memoryPath}.bak`, current, { encoding: "utf8", mode: 0o600 });
    const curatedText = `${curated.trimEnd()}\n${addedNotes}`;
    await writeFile(memoryPath, curatedText, { encoding: "utf8", mode: 0o600 });
    await chmod(memoryPath, 0o600).catch(() => {});
    // Reflect the consolidated memory in the current session's injected index.
    indexSnapshot = buildMemoryIndex(curatedText);
    try {
      await unlink(`${memoryPath}.bak`);
    } catch (error) {
      if (isEnoent(error)) return undefined;
      return `Temporary .bak backup could not be removed: ${errorMessage(error)}`;
    }
    return undefined;
  };

  pi.registerTool({
    name: "review_memory",
    label: "Consolidate Repo Memory",
    description:
      "Consolidates this repository's local memory in one LLM pass (dedupe, prune, regroup); writes a temporary .bak backup removed after a successful save.",
    promptSnippet:
      "Consolidate repo memory (dedupe, prune, regroup); temporary .bak backup removed after success",
    promptGuidelines: [
      'Use review_memory when the user asks to clean up or consolidate repo memory (e.g. "メモリ整理して"), or when memory has grown large or drifted. It rewrites memory.md with a temporary .bak backup that is removed after a successful save (kept if saving fails).',
    ],
    parameters: Type.Object({}),
    async execute(_toolCallId, _params, _signal, _onUpdate, ctx) {
      const result = await consolidateMemoryText(ctx);
      if (result.status === "empty") {
        return { content: [{ type: "text", text: "No repo memory to consolidate." }] };
      }
      if (result.status === "no-model") {
        return {
          content: [{ type: "text", text: "No model selected; cannot consolidate repo memory." }],
        };
      }
      if (result.status === "no-auth") {
        return { content: [{ type: "text", text: `Cannot consolidate repo memory: ${result.error}` }] };
      }
      if (result.status === "no-output") {
        return {
          content: [{ type: "text", text: "Consolidation produced no output; memory left unchanged." }],
        };
      }

      let cleanupWarning: string | undefined;
      try {
        cleanupWarning = await applyConsolidation(result.rawContent, result.curated);
      } catch (error) {
        const { message } = describeApplyError(error, "Failed to apply consolidated memory");
        return { content: [{ type: "text", text: message }] };
      }

      const summary =
        `Repo memory consolidated: ${result.beforeCount} → ${result.afterCount} notes.`;
      if (cleanupWarning) {
        if (ctx.hasUI) {
          ctx.ui.notify(`${summary} ${cleanupWarning}`, "warning");
        }
        return {
          content: [{ type: "text", text: `${summary} ${cleanupWarning}` }],
        };
      }
      if (ctx.hasUI) {
        ctx.ui.notify(
          `Repo memory consolidated: ${result.beforeCount} → ${result.afterCount} notes (temporary .bak removed)`,
          "info",
        );
      }
      return {
        content: [
          {
            type: "text",
            text: `${summary} Temporary .bak backup removed after successful save.`,
          },
        ],
      };
    },
  });

  pi.registerCommand("repo-memory-review", {
    description: "Consolidate repo memory via one LLM pass (dedupe, prune, regroup)",
    handler: async (_args, ctx) => {
      if (ctx.hasUI) {
        ctx.ui.notify("Reviewing repo memory...", "info");
      }
      const result = await consolidateMemoryText(ctx);
      if (result.status === "empty") {
        ctx.ui.notify("No repo memory to review.", "info");
        return;
      }
      if (result.status === "no-model") {
        ctx.ui.notify("No model selected", "warning");
        return;
      }
      if (result.status === "no-auth") {
        ctx.ui.notify(result.error, "warning");
        return;
      }
      if (result.status === "no-output") {
        ctx.ui.notify("Review produced no output.", "warning");
        return;
      }

      if (ctx.hasUI) {
        const confirmed = await ctx.ui.confirm(
          "Apply memory review?",
          `Before: ${result.beforeCount} notes → After: ${result.afterCount} notes. Overwrite memory.md? A temporary .bak backup is removed after a successful save (kept if saving fails).`,
        );
        if (!confirmed) {
          ctx.ui.notify("Cancelled", "info");
          return;
        }
      }

      try {
        const cleanupWarning = await applyConsolidation(result.rawContent, result.curated);
        if (ctx.hasUI) {
          const reviewedSummary =
            `Repo memory reviewed: ${result.beforeCount} → ${result.afterCount} notes`;
          if (cleanupWarning) {
            ctx.ui.notify(`${reviewedSummary}. ${cleanupWarning}`, "warning");
          } else {
            ctx.ui.notify(`${reviewedSummary} (temporary .bak removed)`, "info");
          }
        }
      } catch (error) {
        const { message, level } = describeApplyError(error, "Failed to review repo memory");
        ctx.ui.notify(message, level);
      }
    },
  });
}
