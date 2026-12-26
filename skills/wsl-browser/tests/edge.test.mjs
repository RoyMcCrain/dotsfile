import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire, syncBuiltinESMExports } from 'node:module';
const require = createRequire(import.meta.url);
const childProcess = require('node:child_process');
import { openEdge } from '../scripts/edge.mjs';

const endpoint = { port: 9222, path: '/devtools/browser/0123-abcd', pid: 42 };
const output = JSON.stringify(endpoint);

function mockSpawn(t, callback) {
  const original = childProcess.spawnSync;
  childProcess.spawnSync = (...args) => callback(...args);
  syncBuiltinESMExports();
  t.after(() => {
    childProcess.spawnSync = original;
    syncBuiltinESMExports();
  });
}

function fakeChromium(browser) {
  let calls = 0;
  return {
    chromium: {
      connectOverCDP(url, options) {
        calls += 1;
        assert.equal(url, `ws://127.0.0.1:${endpoint.port}${endpoint.path}`);
        assert.deepEqual(options, { noDefaults: true, timeout: 10000 });
        return browser;
      },
    },
    calls: () => calls,
  };
}

test('openEdge invokes the real PowerShell script from /mnt/c and forwards only the label', async (t) => {
  let invocation;
  mockSpawn(t, (...args) => {
    invocation = args;
    return { status: 0, stdout: output };
  });
  const browser = {
    contexts: () => [{ pages: () => [{ url: () => 'about:blank#wsl-browser-owned' }] }],
  };
  const { chromium } = fakeChromium(browser);
  await openEdge(chromium, 'demo-1');
  assert.equal(invocation[0], '/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe');
  assert.deepEqual(invocation[1].slice(0, 3), ['-NoProfile', '-NonInteractive', '-EncodedCommand']);
  assert.equal(invocation[2].cwd, '/mnt/c');
  assert.equal(invocation[2].env.WSLENV, 'WSL_BROWSER_EDGE_LABEL/w');
  assert.equal(invocation[2].env.WSL_BROWSER_EDGE_LABEL, 'demo-1');
  assert.equal(Object.hasOwn(invocation[2].env, 'PATH'), false);
  const script = Buffer.from(invocation[1][3], 'base64').toString('utf16le');
  assert.match(script, /Get-CimInstance Win32_Process -Filter/);
});

test('openEdge rejects invalid labels before invoking PowerShell', async (t) => {
  mockSpawn(t, () => assert.fail('PowerShell must not run'));
  const chromium = { connectOverCDP: () => assert.fail('CDP must not connect') };
  for (const label of [undefined, '', '../demo', 'Demo', 'a'.repeat(33), 'demo\n']) {
    await assert.rejects(openEdge(chromium, label), /Invalid Edge profile label/);
  }
});

test('openEdge rejects malformed endpoints without connecting', async (t) => {
  const { chromium, calls } = fakeChromium();
  const result = { status: 0 };
  mockSpawn(t, () => result);
  for (
    const invalid of [
      { port: 0 },
      { port: 65536 },
      { pid: 0 },
      { path: 'x' + endpoint.path },
      { path: endpoint.path + '?test' },
      { path: [endpoint.path] },
    ]
  ) {
    result.stdout = JSON.stringify({ ...endpoint, ...invalid });
    await assert.rejects(openEdge(chromium, 'demo'), /invalid endpoint/);
  }
  assert.equal(calls(), 0);
});

test('PowerShell failure takes precedence over endpoint output', async (t) => {
  const { chromium, calls } = fakeChromium();
  mockSpawn(t, () => ({ status: 1, stdout: output }));
  await assert.rejects(openEdge(chromium, 'demo'), /startup verification failed/);
  assert.equal(calls(), 0);
});

test('openEdge connects without defaults and close sends Browser.close then disconnects', async (t) => {
  mockSpawn(t, () => ({ status: 0, stdout: output }));
  const calls = [];
  const page = { url: () => 'about:blank#wsl-browser-owned' };
  const browser = {
    close: () => Promise.resolve(calls.push('disconnect')),
    contexts: () => [{ pages: () => [{ url: () => 'about:blank' }, page] }],
    newBrowserCDPSession: () => ({
      send: (method) => calls.push(method),
      detach: () => Promise.resolve(calls.push('detach')),
    }),
  };
  const { chromium, calls: connectCalls } = fakeChromium(browser);
  const opened = await openEdge(chromium, 'demo');
  assert.equal(opened.page, page);
  await opened.close();
  assert.equal(connectCalls(), 1);
  assert.deepEqual(calls, ['Browser.close', 'detach', 'disconnect']);
});

test('a missing marker opens a new tab rather than using an existing tab', async (t) => {
  mockSpawn(t, () => ({ status: 0, stdout: output }));
  const fresh = {};
  const context = { pages: () => [{ url: () => 'about:blank' }], newPage: () => fresh };
  const { chromium } = fakeChromium({ contexts: () => [context] });
  assert.equal((await openEdge(chromium, 'demo')).page, fresh);
});

test('openEdge requests gentle cleanup and rethrows a safe error when CDP connection fails', async (t) => {
  const invocations = [];
  mockSpawn(t, (...args) => {
    invocations.push(args);
    return { status: 0, stdout: output };
  });
  const chromium = {
    connectOverCDP: (_url, options) => {
      assert.deepEqual(options, { noDefaults: true, timeout: 10000 });
      throw new Error('private detail');
    },
  };
  await assert.rejects(openEdge(chromium, 'demo'), (error) => {
    assert.equal(error.message, 'Could not connect to the verified dedicated Edge profile');
    assert.doesNotMatch(error.message, /private detail/);
    return true;
  });
  assert.equal(invocations.length, 2);
  const args = invocations[1][1];
  assert.equal(args.length, 4);
  assert.ok(Buffer.from(args[3], 'base64').toString('utf16le').endsWith(`} ${endpoint.pid}`));
});
