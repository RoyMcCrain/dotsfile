import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { safeName } from '../scripts/actions.mjs';

const cli = new URL('../scripts/wsl-browser.mjs', import.meta.url);

test('session names reject path and oversized input', () => {
  assert.equal(safeName('docs-1'), true);
  assert.equal(safeName('../docs'), false);
  assert.equal(safeName('x'.repeat(33)), false);
});

test('CLI refuses unsafe URL and invalid session name without browser startup', async () => {
  const invalid = await run(['../bad', 'status']);
  assert.notEqual(invalid.code, 0);
  assert.deepEqual(JSON.parse(invalid.stderr), { error: 'invalid_name' });
  for (
    const address of ['file:///invalid-fixture', 'http://test@127.0.0.1:1/', 'http://:test@127.0.0.1:1/']
  ) {
    const result = await run(['test', 'open', address]);
    assert.equal(result.code, 1);
    assert.deepEqual(JSON.parse(result.stderr), { error: 'invalid_url' });
  }
  const empty = await run(['test', 'open', 'http://127.0.0.1:1/', '--edge', '']);
  assert.deepEqual(JSON.parse(empty.stderr), { error: 'invalid_arguments' });
});

test(
  'a navigation failure releases the worker and its session name',
  { skip: !process.env.DISPLAY },
  async () => {
    const name = `unavailable-${process.pid}`;
    const result = await run([name, 'open', 'http://127.0.0.1:1/']);
    assert.equal(result.code, 1);
    assert.equal((await run([name, 'status'])).code, 1);
  },
);

test('local browser session supports read, interaction, headers and close', {
  skip: !process.env.DISPLAY && !process.env.WAYLAND_DISPLAY,
}, async (t) => {
  const server = createServer((req, res) => {
    res.setHeader('set-cookie', 'private=never-return');
    if (req.url.includes('.js')) {
      return res.writeHead(200, { 'content-type': 'text/javascript' }).end('void 0');
    }
    if (req.url.endsWith('.css')) {
      return res.writeHead(200, { 'content-type': 'text/css' }).end('body{}');
    }
    res.setHeader('content-type', 'text/html');
    res.end(
      `<!doctype html><script src="/app.js?token=query-value"></script><link rel="stylesheet" href="/app.css">
      <script src="http://localhost:${server.address().port}/external.js"></script>
      <input aria-label="Name: required"><input type="password" aria-label="Password" value="dummy-only">
      <input name="otp" aria-label="Code">
      <button onclick="document.querySelector('p').textContent='Clicked '+document.querySelector('input').value">Go</button>
      <button>Go</button><a href="/next?token=query-value#private-fragment">Next</a><p>Ready</p>`,
    );
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(async () => {
    await run([`test-${process.pid}`, 'close']);
    await new Promise((resolve) => server.close(resolve));
  });
  const name = `test-${process.pid}`;
  const url = `http://127.0.0.1:${server.address().port}/?private=query-value#private-fragment`;
  const opened = await run([name, 'open', url]);
  assert.equal(opened.code, 0, opened.stderr);
  assert.equal(JSON.parse(opened.stdout).url, url.split('?')[0]);
  const read = await run([name, 'read']);
  assert.equal(read.code, 0);
  const tree = JSON.parse(read.stdout).snapshot;
  assert.doesNotMatch(tree, /query-value|private-fragment|never-return|dummy-only/);
  assert.match(tree, /Ready/);
  const password = tree.match(/textbox "Password" .*\[ref=([^\]]+)\]/)?.[1];
  assert.ok(password);
  assert.equal(
    JSON.parse((await run([name, 'fill', password, 'dummy'])).stdout).error,
    'sensitive_field',
  );
  const otp = tree.match(/textbox "Code" .*\[ref=([^\]]+)\]/)?.[1];
  assert.ok(otp);
  assert.equal(JSON.parse((await run([name, 'fill', otp, '123'])).stdout).error, 'sensitive_field');
  assert.equal(JSON.parse((await run([name, 'click', 'e999'])).stdout).error, 'invalid_ref');
  const ref = tree.match(/textbox "Name: required" .*\[ref=([^\]]+)\]/)?.[1];
  assert.ok(ref);
  assert.equal((await run([name, 'fill', ref, 'hello'])).code, 0);
  const reread = await run([name, 'read']);
  assert.doesNotMatch(reread.stdout, /hello|dummy-only|query-value/);
  const button = JSON.parse(reread.stdout).snapshot.match(/button .*\[ref=([^\]]+)\]/)?.[1];
  assert.ok(button);
  assert.equal((await run([name, 'click', button])).code, 0);
  assert.match((await run([name, 'read'])).stdout, /Clicked hello/);
  const headers = await run([name, 'headers']);
  const entries = JSON.parse(headers.stdout).entries;
  assert.ok(
    entries.every((entry) => entry.path.startsWith('/') && entry.headers['set-cookie'] === undefined),
  );
  assert.deepEqual(entries.map((entry) => entry.path).sort(), ['/app.css', '/app.js']);
  assert.equal(entries[0].status, 200);
  assert.deepEqual(Object.keys(entries[0].headers).sort(), [
    'cache-control',
    'cf-cache-status',
    'content-encoding',
    'content-length',
    'content-type',
  ]);
  assert.doesNotMatch(headers.stdout, /set-cookie|never-return|query-value|private-fragment/);
});

function run(args) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [cli.pathname, ...args], { timeout: 4500 });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (chunk) => {
      stdout += chunk;
    });
    child.stderr.on('data', (chunk) => {
      stderr += chunk;
    });
    child.on('close', (code) => resolve({ code, stdout, stderr }));
  });
}
