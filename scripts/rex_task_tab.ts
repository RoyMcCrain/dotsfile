// Runs a command in a Rex tab and relays its stdout and stderr to this process.
import { spawn, type ChildProcessByStdio } from "node:child_process";
import { once } from "node:events";
import {
  accessSync,
  chmodSync,
  constants as fsConstants,
  fstatSync,
  mkdtempSync,
  rmSync,
  statSync,
  writeSync,
} from "node:fs";
import { createConnection, createServer, type Server, type Socket } from "node:net";
import { constants as osConstants } from "node:os";
import { delimiter, join } from "node:path";
import { StringDecoder } from "node:string_decoder";
import type { Readable } from "node:stream";
import { fileURLToPath } from "node:url";
import { cleanTerminalText, TAB_FD_ENV } from "./rex_task_log.ts";

type Job = { argv: string[]; env: NodeJS.ProcessEnv; cwd: string };
type Frame = { type: string; payload: Buffer };
type TabMode = "events" | "plain" | undefined;
type Session = {
  group: number | undefined;
  completed: boolean;
  interrupting: boolean;
};

const TAB_MODE_ENV = "REX_TASK_LOG";
const CHILD_TAB_FD = 3;
const MAX_TAB_LINE_BYTES = 4096;
const HEADER_SIZE = 5;
const REX_TIMEOUT_MS = 15_000;
const ACCEPT_TIMEOUT_MS = 10_000;
const GROUP_GRACE_MS = 3_000;
const OUTPUT_GRACE_MS = 1_000;
const CANNOT_START = "OSError: command could not start\n";
const SCRIPT_PATH = fileURLToPath(import.meta.url);
const STOP_SIGNALS = ["SIGHUP", "SIGINT", "SIGTERM"] as const;

const delay = (ms: number): Promise<void> =>
  new Promise((resolve) => setTimeout(resolve, ms));

const signalNumber = (signal: NodeJS.Signals | null): number =>
  signal ? osConstants.signals[signal] : 0;

const exitCodeOf = (code: number | null, signal: NodeJS.Signals | null): number =>
  code ?? 128 + signalNumber(signal);

const errnoCode = (error: unknown): string | undefined =>
  (error as NodeJS.ErrnoException | undefined)?.code;

const startFailureCode = (error: unknown): number =>
  errnoCode(error) === "ENOENT" ? 127 : 126;

// Frames are: 1 byte type, 4 bytes big-endian payload length, payload.
// Types: "j" job (parent to worker), "o" stdout, "e" stderr, "x" exit code.
const encodeFrame = (type: string, payload: Buffer): Buffer => {
  const header = Buffer.alloc(HEADER_SIZE);
  header.write(type, 0, "ascii");
  header.writeUInt32BE(payload.length, 1);
  return Buffer.concat([header, payload]);
};

const exitFrame = (code: number): Buffer => {
  const payload = Buffer.alloc(4);
  payload.writeInt32BE(code);
  return encodeFrame("x", payload);
};

const nextFrame = (pending: Buffer): Frame | undefined => {
  if (pending.length < HEADER_SIZE) return undefined;
  const size = pending.readUInt32BE(1);
  if (pending.length < HEADER_SIZE + size) return undefined;
  return {
    type: pending.toString("ascii", 0, 1),
    payload: pending.subarray(HEADER_SIZE, HEADER_SIZE + size),
  };
};

async function* readFrames(source: AsyncIterable<Buffer>): AsyncGenerator<Frame> {
  let pending = Buffer.alloc(0);
  for await (const chunk of source) {
    pending = Buffer.concat([pending, chunk]);
    for (let frame = nextFrame(pending); frame; frame = nextFrame(pending)) {
      yield frame;
      pending = pending.subarray(HEADER_SIZE + frame.payload.length);
    }
  }
}

const writeFrame = (socket: Socket, type: string, payload: Buffer): boolean =>
  socket.write(encodeFrame(type, payload));

class StartupTimeoutError extends Error {}

const disconnected = (): Error => {
  const error = new Error("bridge disconnected");
  error.name = "ConnectionError";
  return error;
};

const errorName = (error: unknown): string =>
  error instanceof Error ? error.name : "Error";

const reportFailure = (error: unknown): number => {
  const message =
    error instanceof StartupTimeoutError
      ? "Rex task tab startup timed out"
      : `Rex task bridge failed: ${errorName(error)}`;
  process.stderr.write(`${message}\n`);
  return 1;
};

const flushStreams = (): Promise<unknown[]> =>
  Promise.all(
    [process.stdout, process.stderr].map(
      (stream) => new Promise((resolve) => stream.write("", resolve)),
    ),
  );

const writeStream = async (
  stream: NodeJS.WriteStream,
  data: Buffer,
): Promise<void> => {
  if (!stream.write(data)) await once(stream, "drain");
};

const withDeadline = <T>(task: Promise<T>, ms: number): Promise<T> =>
  new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new StartupTimeoutError()), ms);
    task.then(resolve, reject).finally(() => clearTimeout(timer));
  });

const isExecutable = (path: string): boolean => {
  try {
    accessSync(path, fsConstants.X_OK);
    return statSync(path).isFile();
  } catch {
    return false;
  }
};

const hasExecutable = (name: string): boolean =>
  (process.env.PATH ?? "")
    .split(delimiter)
    .some((dir) => isExecutable(join(dir || ".", name)));

const launchAvailable = (command: string[]): boolean =>
  Boolean(process.env.REX_BLOCK) &&
  command.length > 0 &&
  hasExecutable("rex");

const childEnv = (parentEnv: NodeJS.ProcessEnv): NodeJS.ProcessEnv => {
  const env: NodeJS.ProcessEnv = { ...parentEnv, PI_REX_TASK_TABS: "0" };
  delete env[TAB_MODE_ENV];
  delete env[TAB_FD_ENV];
  return env;
};

const runDirect = (command: string[]): Promise<number> =>
  new Promise((resolve) => {
    const child = spawn(command[0], command.slice(1), {
      stdio: "inherit",
      env: childEnv(process.env),
    });
    for (const signal of STOP_SIGNALS) {
      process.on(signal, () => child.kill(signal));
    }
    child.once("error", (error) => {
      process.stderr.write(CANNOT_START);
      resolve(startFailureCode(error));
    });
    child.once("exit", (code, signal) => resolve(exitCodeOf(code, signal)));
  });

const runRexWindow = (args: string[]): Promise<number> =>
  new Promise((resolve, reject) => {
    const child = spawn("rex", args, { stdio: "ignore" });
    const timer = setTimeout(() => {
      child.kill("SIGKILL");
      reject(new StartupTimeoutError());
    }, REX_TIMEOUT_MS);
    child.once("error", (error) => {
      clearTimeout(timer);
      reject(error);
    });
    child.once("exit", (code, signal) => {
      clearTimeout(timer);
      resolve(exitCodeOf(code, signal));
    });
  });

const rexArgs = (label: string, block: string, cwd: string, socketPath: string): string[] => [
  "window",
  "new",
  label,
  "-s",
  block,
  "-c",
  cwd,
  "--focus=false",
  "--shell=none",
  "--",
  process.execPath,
  "--config=/dev/null",
  "--no-env-file",
  "--no-install",
  "run",
  SCRIPT_PATH,
  "--worker",
  socketPath,
];

const listen = (server: Server, socketPath: string): Promise<void> =>
  new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(socketPath, () => {
      chmodSync(socketPath, 0o600);
      resolve();
    });
  });

const sendJob = (socket: Socket, command: string[]): void => {
  const job: Job = { argv: command, env: process.env, cwd: process.cwd() };
  socket.write(encodeFrame("j", Buffer.from(JSON.stringify(job))));
};

const relayUntilExit = async (socket: Socket): Promise<number> => {
  for await (const frame of readFrames(socket)) {
    if (frame.type === "x") {
      await flushStreams();
      return frame.payload.readInt32BE(0);
    }
    await writeStream(
      frame.type === "e" ? process.stderr : process.stdout,
      frame.payload,
    );
  }
  throw disconnected();
};

const bridge = async (
  socketPath: string,
  label: string,
  command: string[],
): Promise<number> => {
  const server = createServer();
  try {
    await listen(server, socketPath);
    // Listen before starting rex: the worker may connect before rex returns.
    const connection = once(server, "connection");
    const block = process.env.REX_BLOCK ?? "";
    const rexCode = await runRexWindow(
      rexArgs(label, block, process.cwd(), socketPath),
    );
    if (rexCode !== 0) {
      process.stderr.write(`rex window new failed (exit ${rexCode})\n`);
      return rexCode;
    }
    const [socket] = await withDeadline(connection, ACCEPT_TIMEOUT_MS);
    sendJob(socket, command);
    return await relayUntilExit(socket);
  } catch (error) {
    return reportFailure(error);
  } finally {
    server.close();
  }
};

const launchTab = async (label: string, command: string[]): Promise<number> => {
  const dir = mkdtempSync("/tmp/rex-task-");
  chmodSync(dir, 0o700);
  const cleanup = (): void => rmSync(dir, { recursive: true, force: true });
  for (const signal of STOP_SIGNALS) {
    process.once(signal, () => {
      cleanup();
      process.exit(128 + signalNumber(signal));
    });
  }
  try {
    return await bridge(join(dir, "bridge.sock"), label, command);
  } finally {
    cleanup();
  }
};

const groupAlive = (group: number): boolean => {
  try {
    process.kill(-group, 0);
    return true;
  } catch (error) {
    return errnoCode(error) === "EPERM";
  }
};

const signalGroup = (group: number, signal: NodeJS.Signals): void => {
  try {
    process.kill(-group, signal);
  } catch {
    // The group already exited.
  }
};

// Runners may need a moment to stop their own child process groups.
const terminateGroup = async (group: number): Promise<void> => {
  signalGroup(group, "SIGTERM");
  const deadline = Date.now() + GROUP_GRACE_MS;
  while (groupAlive(group) && Date.now() < deadline) await delay(50);
  if (groupAlive(group)) signalGroup(group, "SIGKILL");
};

const interrupt = (session: Session, code: number): void => {
  if (session.interrupting) return;
  session.interrupting = true;
  void (async () => {
    if (session.group !== undefined && !session.completed) {
      await terminateGroup(session.group);
    }
    process.exit(code);
  })();
};

const tabModeOf = (env: NodeJS.ProcessEnv): TabMode => {
  const mode = env[TAB_MODE_ENV];
  return mode === "events" || mode === "plain" ? mode : undefined;
};

const workerEnv = (parentEnv: NodeJS.ProcessEnv, mode: TabMode): NodeJS.ProcessEnv => {
  const env = childEnv(parentEnv);
  delete env.REX_BLOCK;
  if (process.env.REX_BLOCK !== undefined) env.REX_BLOCK = process.env.REX_BLOCK;
  if (mode === "events") env[TAB_FD_ENV] = String(CHILD_TAB_FD);
  return env;
};

// Tab output is best effort: a closed tab must not stop the job.
const writeTab = (text: string): void => {
  try {
    writeSync(1, text);
  } catch {
    // The tab is gone.
  }
};

const writeTabLine = (line: string): void =>
  writeTab(`\r\x1b[2K${cleanTerminalText(line)}\n`);

const showInTab = (source: Readable): void => {
  const decoder = new StringDecoder("utf8");
  let pending = "";
  source.on("data", (chunk: Buffer) => {
    const lines = (pending + decoder.write(chunk)).split("\n");
    pending = lines.pop() ?? "";
    lines.forEach(writeTabLine);
    if (Buffer.byteLength(pending) <= MAX_TAB_LINE_BYTES) return;
    writeTabLine(pending);
    pending = "";
  });
  source.once("end", () => {
    const rest = pending + decoder.end();
    if (rest !== "") writeTabLine(rest);
  });
};

const startChild = (
  job: Job,
  mode: TabMode,
  session: Session,
): Promise<ChildProcessByStdio<null, Readable, Readable>> =>
  new Promise((resolve, reject) => {
    const child = spawn(job.argv[0], job.argv.slice(1), {
      cwd: job.cwd,
      env: workerEnv(job.env, mode),
      detached: true,
      stdio: ["ignore", "pipe", "pipe", ...(mode === "events" ? [1] : [])],
    }) as ChildProcessByStdio<null, Readable, Readable>;
    session.group = child.pid;
    child.once("spawn", () => resolve(child));
    child.on("error", reject);
  });

const relayOutput = (
  source: Readable,
  type: "o" | "e",
  socket: Socket,
  session: Session,
): void => {
  source.on("data", (chunk: Buffer) => {
    if (session.completed) return;
    if (!writeFrame(socket, type, chunk)) {
      source.pause();
      socket.once("drain", () => source.resume());
    }
  });
};

const secondsSince = (started: number): number =>
  Math.floor((Date.now() - started) / 1000);

const startTicker = (started: number): ReturnType<typeof setInterval> => {
  writeTab("\r\x1b[2K実行中...");
  return setInterval(() => {
    writeTab(`\r\x1b[2K実行中... ${secondsSince(started)}秒`);
  }, 1000);
};

const statusText = (code: number | null, signal: NodeJS.Signals | null): string =>
  code === 0 ? "完了" : `失敗（終了コード ${code ?? -signalNumber(signal)}）`;

// Once interrupted, interrupt() ends the process after the group stops.
const finish = (socket: Socket, session: Session, code: number): Promise<number> =>
  new Promise((resolve) => {
    if (session.interrupting) return;
    session.completed = true;
    socket.end(exitFrame(code), () => resolve(code));
  });

const reportCannotStart = (
  socket: Socket,
  session: Session,
  error: unknown,
): Promise<number> => {
  writeFrame(socket, "e", Buffer.from(CANNOT_START));
  return finish(socket, session, startFailureCode(error));
};

const runJob = async (socket: Socket, job: Job, session: Session): Promise<number> => {
  const mode = tabModeOf(job.env);
  let child: ChildProcessByStdio<null, Readable, Readable>;
  try {
    child = await startChild(job, mode, session);
  } catch (error) {
    return reportCannotStart(socket, session, error);
  }
  const closed = once(child, "close").then(() => true);
  const started = Date.now();
  const ticker = startTicker(started);
  relayOutput(child.stdout, "o", socket, session);
  relayOutput(child.stderr, "e", socket, session);
  if (mode !== undefined) showInTab(child.stderr);
  if (mode === "plain") showInTab(child.stdout);
  const [code, signal] = (await once(child, "exit")) as [
    number | null,
    NodeJS.Signals | null,
  ];
  clearInterval(ticker);
  if (!session.interrupting) {
    writeTab(
      `\r\x1b[2K${statusText(code, signal)}、経過 ${secondsSince(started)}秒\n`,
    );
  }
  await drainOutput(child, closed);
  return finish(socket, session, exitCodeOf(code, signal));
};

// A paused stream means the parent is still reading. Two unpaused checks in a row
// mean only a background grandchild holds the pipe, so stop waiting.
const drainOutput = async (
  child: ChildProcessByStdio<null, Readable, Readable>,
  closed: Promise<boolean>,
): Promise<void> => {
  let unpausedChecks = 0;
  while (unpausedChecks < 2) {
    if (await Promise.race([closed, delay(OUTPUT_GRACE_MS / 2)])) return;
    const paused = child.stdout.isPaused() || child.stderr.isPaused();
    unpausedChecks = paused ? 0 : unpausedChecks + 1;
  }
};

const readJob = async (incoming: AsyncGenerator<Frame>): Promise<Job> => {
  const first = await incoming.next();
  if (first.done || first.value.type !== "j") {
    throw new Error("invalid bridge handoff");
  }
  return JSON.parse(first.value.payload.toString()) as Job;
};

const watchParent = async (
  incoming: AsyncGenerator<Frame>,
  session: Session,
): Promise<void> => {
  try {
    for await (const _frame of incoming) {
      // The parent sends only the job frame.
    }
  } catch {
    // A socket error means the parent is gone.
  }
  if (!session.completed) interrupt(session, 1);
};

const runWorker = async (socketPath: string): Promise<number> => {
  const session: Session = {
    group: undefined,
    completed: false,
    interrupting: false,
  };
  for (const signal of STOP_SIGNALS) {
    process.on(signal, () => interrupt(session, 128 + signalNumber(signal)));
  }
  const socket = createConnection(socketPath);
  await once(socket, "connect");
  const incoming = readFrames(socket);
  const job = await readJob(incoming);
  void watchParent(incoming, session);
  return runJob(socket, job, session);
};

const main = (args: string[]): Promise<number> => {
  if (args[0] === "--worker" && args.length >= 2) {
    return runWorker(args[1]).catch(reportFailure);
  }
  if (args.length < 4 || args[0] !== "--label" || args[2] !== "--") {
    return Promise.resolve(2);
  }
  const [, label, , ...command] = args;
  if (!launchAvailable(command)) return runDirect(command);
  return launchTab(label, command).catch(reportFailure);
};

main(process.argv.slice(2))
  .then(async (code) => {
    await flushStreams();
    process.exit(code);
  });
