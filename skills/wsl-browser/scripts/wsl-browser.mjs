#!/usr/bin/env node
import { spawn } from 'node:child_process';
import { chmod, mkdir } from 'node:fs/promises';
import { connect } from 'node:net';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { runWorker, safeName } from './actions.mjs';

const state = join(homedir(), '.local/state/wsl-browser');
const args = process.argv.slice(2);
if (args[0] === '--worker') {
  try {
    const initial = await new Promise((resolve, reject) => {
      process.once('message', resolve);
      process.once('disconnect', () => reject(new Error('worker_failed')));
    });
    await runWorker(args[1], initial);
  } catch {
    if (process.connected) process.disconnect();
    process.exitCode = 1;
  }
} else {
  try {
    await main();
  } catch (error) {
    const message =
      ['invalid_name', 'invalid_url', 'invalid_arguments', 'startup_failed', 'timeout'].includes(
          error.message,
        )
        ? error.message
        : 'request_failed';
    console.error(JSON.stringify({ error: message }));
    process.exitCode = 1;
  }
}

async function main() {
  if (args.length === 1 && ['help', '--help', '-h'].includes(args[0])) return help();
  const command = parseCommand(args);
  if (command.open) await openSession(command);
  const response = await request(command.socketPath, command.payload);
  console.log(JSON.stringify(response));
  if (response.error) process.exitCode = 1;
}
function parseCommand(argv) {
  const name = argv[0];
  if (!safeName(name)) throw new Error('invalid_name');
  const socketPath = join(state, `${name}.sock`);
  if (argv[1] === 'open') {
    return { name, socketPath, open: parseOpen(argv), payload: { action: 'status' } };
  }
  return { socketPath, payload: parseAction(argv) };
}
function parseOpen(argv) {
  const url = parseUrl(argv[2]);
  const edgeAt = argv.indexOf('--edge');
  const hasEdge = edgeAt >= 0;
  if (argv.length !== (hasEdge ? 5 : 3) || (hasEdge && (edgeAt !== 3 || !argv[4]))) {
    throw new Error('invalid_arguments');
  }
  return { url: url.href, edge: hasEdge ? argv[4] : null };
}
function parseUrl(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    throw new Error('invalid_url');
  }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) {
    throw new Error('invalid_url');
  }
  return url;
}
function parseAction(argv) {
  const verb = argv[1];
  if (['status', 'read', 'screenshot', 'headers', 'close'].includes(verb) && argv.length === 2) {
    return { action: verb };
  }
  if (verb === 'click' && argv.length === 3) return { action: verb, ref: argv[2] };
  if (verb === 'fill' && argv.length === 4) return { action: verb, ref: argv[2], text: argv[3] };
  throw new Error('invalid_arguments');
}
async function openSession({ name, open }) {
  await mkdir(state, { recursive: true, mode: 0o700 });
  await chmod(state, 0o700);
  const child = spawn(process.execPath, [fileURLToPath(import.meta.url), '--worker', name], {
    detached: true,
    stdio: ['ignore', 'ignore', 'ignore', 'ipc'],
  });
  await new Promise((resolve, reject) => {
    const fail = () => {
      clearTimeout(timer);
      reject(new Error('startup_failed'));
    };
    const timer = setTimeout(fail, 70000);
    child.once('error', fail);
    child.once('exit', fail);
    child.once('message', () => {
      clearTimeout(timer);
      child.disconnect();
      child.unref();
      resolve();
    });
    child.send(open);
  });
}
function request(path, payload) {
  return new Promise((resolve, reject) => {
    const socket = connect(path).setEncoding('utf8');
    let data = '';
    const timer = setTimeout(() => {
      socket.destroy();
      reject(new Error('timeout'));
    }, 15000);
    socket.on('connect', () => socket.write(`${JSON.stringify(payload)}\n`));
    socket.on('data', (chunk) => {
      data += chunk;
      if (data.includes('\n')) {
        clearTimeout(timer);
        socket.end();
        try {
          resolve(JSON.parse(data));
        } catch {
          reject(new Error('invalid_response'));
        }
      }
    });
    socket.on('error', (error) => {
      clearTimeout(timer);
      reject(error);
    });
  });
}
function help() {
  console.log(
    'Usage: wsl-browser <name> open <http(s)URL> [--edge <label>] | <name> status|read|click <ref>|fill <ref> <plain-text>|screenshot|headers|close',
  );
}
