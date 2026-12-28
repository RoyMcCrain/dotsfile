import { existsSync } from "node:fs";
import { mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

export const SCRIPTS = join(import.meta.dirname!, "../scripts");

export type RunResult = { code: number; out: string; err: string };

// Runs one script with a clean environment; READER_FEED is set only when given.
export const runScript = (script: string, args: string[], readerFeed?: string): RunResult => {
  const env: Record<string, string> = Object.fromEntries(
    Object.entries(process.env).filter((entry): entry is [string, string] => entry[1] !== undefined && entry[0] !== "READER_FEED"),
  );
  if (readerFeed !== undefined) env.READER_FEED = readerFeed;
  const result = Bun.spawnSync([process.execPath, join(SCRIPTS, script), ...args], { env });
  return {
    code: result.exitCode,
    out: result.stdout.toString(),
    err: result.stderr.toString(),
  };
};

export const tempDir = (): Promise<string> => mkdtemp(join(tmpdir(), "first-reader-"));

export const writeDraft = async (dir: string, name: string, text: string): Promise<string> => {
  const path = join(dir, name);
  await writeFile(path, text);
  return path;
};

export const waitFor = async (path: string, timeoutMs = 10_000): Promise<void> => {
  const deadline = Date.now() + timeoutMs;
  while (!existsSync(path)) {
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${path}`);
    await Bun.sleep(50);
  }
  // the ready file is written in one call; a short wait lets the write finish
  await Bun.sleep(20);
};

// Words that cannot be confused with the script's own output.
export const paragraph = (marker: string, words = 90): string =>
  `${marker} ${Array.from({ length: words - 1 }, (_, i) => `w${i}`).join(" ")}.`;
