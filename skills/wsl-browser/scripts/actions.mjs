import { chmod, mkdir } from 'node:fs/promises';
import { createServer } from 'node:net';
import { once } from 'node:events';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createRequire } from 'node:module';

export const safeName = (name) => typeof name === 'string' && /^[A-Za-z0-9_-]{1,32}$/.test(name);
const headerNames = [
  'content-type',
  'content-encoding',
  'content-length',
  'cf-cache-status',
  'cache-control',
];
const inputRoles = /^\s*- ['"]?(textbox|searchbox|combobox|spinbutton)\b/;
const sensitive = /password|passcode|one-time|otp|token|secret/i;

export async function runWorker(name, initial) {
  if (!safeName(name) || !initial || !['http:', 'https:'].includes(new URL(initial.url).protocol)) {
    throw new Error('worker_failed');
  }
  process.umask(0o077);
  const state = join(homedir(), '.local/state/wsl-browser');
  const socketPath = join(state, `${name}.sock`);
  await mkdir(state, { recursive: true, mode: 0o700 });
  await chmod(state, 0o700);
  const server = createServer();
  server.listen(socketPath);
  await once(server, 'listening');
  await chmod(socketPath, 0o600);
  let connection;
  let idle;
  let closing = false;
  const shutdown = async () => {
    if (closing) return;
    closing = true;
    clearInterval(idle);
    await new Promise((resolve) => server.close(resolve));
    await cleanup(connection);
    process.exitCode = 0;
  };
  try {
    const require = createRequire(import.meta.url);
    const { chromium } = require(
      join(homedir(), '.local/share/wsl-browser/node_modules/playwright-core'),
    );
    connection = await connectBrowser(initial, chromium);
    const { page, browser } = connection;
    page.on('close', () => {
      void shutdown();
    });
    browser?.on('disconnected', () => {
      void shutdown();
    });
    const origin = new URL(initial.url).origin;
    const responses = new Map();
    const refs = new Map();
    let lastUse = Date.now();
    trackResponses(page, origin, responses);
    await page.goto(initial.url, { waitUntil: 'domcontentloaded', timeout: 30000 });
    const options = {
      page,
      origin,
      name,
      responses,
      refs,
      shutdown,
      activity: () => {
        lastUse = Date.now();
      },
    };
    server.on('connection', (socket) => attachSocket(socket, options));
    idle = setInterval(() => {
      if (Date.now() - lastUse > 30 * 60_000) void shutdown();
    }, 60000);
    process.send?.({ ready: true });
  } catch {
    await new Promise((resolve) => server.close(resolve));
    await cleanup(connection);
    throw new Error('worker_failed');
  }
}
async function cleanup(connection) {
  try {
    if (connection?.edge) await connection.edge.close();
    else {
      await connection?.context?.close();
      await connection?.browser?.close();
    }
  } catch { /* Cleanup is best effort. */ }
}
function attachSocket(socket, options) {
  let input = '';
  socket.setEncoding('utf8');
  socket.setTimeout(15000, () => socket.destroy());
  socket.on('data', async (chunk) => {
    input += chunk;
    if (input.length > 65536) {
      socket.end('');
      return;
    }
    const newline = input.indexOf('\n');
    if (newline < 0) return;
    socket.removeAllListeners('data');
    let result;
    try {
      const command = JSON.parse(input.slice(0, newline));
      options.activity();
      result = await handleCommand(command, options);
    } catch {
      result = { error: 'request_failed' };
    }
    socket.end(`${JSON.stringify(result)}\n`);
  });
}
function trackResponses(page, origin, responses) {
  page.on('response', (response) => {
    try {
      const u = new URL(response.url());
      if (u.origin !== origin || !['script', 'stylesheet'].includes(response.request().resourceType())) {
        return;
      }
      const raw = response.headers();
      responses.set(u.pathname, {
        status: response.status(),
        headers: Object.fromEntries(headerNames.map((key) => [key, raw[key] ?? null])),
      });
    } catch { /* Ignore malformed response URLs. */ }
  });
}
async function connectBrowser(initial, chromium) {
  if (initial.edge) {
    const edge = await (await import('./edge.mjs')).openEdge(chromium, initial.edge);
    return { edge, browser: null, context: edge.page.context(), page: edge.page };
  }
  const browser = await chromium.launch({ headless: false, chromiumSandbox: true });
  const context = await browser.newContext({ locale: 'ja-JP' });
  return { edge: null, browser, context, page: await context.newPage() };
}
function handleCommand(command, { page, origin, name, responses, refs, shutdown }) {
  if (command.action === 'close') {
    void shutdown();
    return { ok: true };
  }
  if (command.action === 'status') return { url: safeUrl(page.url()) };
  if (new URL(page.url()).origin !== origin) return { error: 'cross_origin_restricted' };
  if (command.action === 'read') return readPage(page, refs);
  if (command.action === 'headers') {
    return { entries: [...responses].map(([path, value]) => ({ path, ...value })) };
  }
  if (command.action === 'screenshot') return screenshot(page, name);
  if (['click', 'fill'].includes(command.action)) return interact(page, refs, command);
  return { error: 'invalid_action' };
}
async function readPage(page, refs) {
  const snapshot = await page.locator('body').ariaSnapshot({ mode: 'ai' });
  refs.clear();
  let inputIndent = null;
  const scrubbed = snapshot.split('\n').map((line) => {
    const indent = line.length - line.trimStart().length;
    if (inputIndent !== null && indent > inputIndent) return '';
    inputIndent = null;
    if (inputRoles.test(line)) {
      inputIndent = indent;
      line = line.match(/^.*?\[ref=e\d+\]/)?.[0] ?? '- textbox';
    }
    const ref = line.match(/\[ref=(e\d+)\]/)?.[1];
    if (ref) refs.set(ref, page.getByRef(ref));
    return line;
  }).join('\n');
  return {
    url: safeUrl(page.url()),
    snapshot: scrubbed.replace(/^\s*- \/url:.*$/gm, '').slice(0, 20000),
  };
}
async function screenshot(page, name) {
  const path = join(homedir(), '.local/state/wsl-browser', `${name}-${Date.now()}.png`);
  await page.screenshot({ path });
  await chmod(path, 0o600);
  return { path };
}
async function interact(page, refs, command) {
  const locator = refs.get(command.ref);
  if (!locator) return { error: 'invalid_ref' };
  if (command.action === 'click') await locator.click({ timeout: 10000 });
  else {
    const attrs = await Promise.all(
      ['type', 'name', 'autocomplete', 'aria-label'].map((key) => locator.getAttribute(key)),
    );
    if (
      attrs.some((value) => sensitive.test(value ?? '')) || attrs[0] === 'password' ||
      attrs[2] === 'one-time-code'
    ) return { error: 'sensitive_field' };
    await locator.fill(String(command.text ?? ''), { timeout: 10000 });
  }
  return { ok: true, url: safeUrl(page.url()) };
}
function safeUrl(value) {
  try {
    const u = new URL(value);
    return `${u.origin}${u.pathname}`;
  } catch {
    return '';
  }
}
