import test from 'node:test';
import assert from 'node:assert/strict';
import { chmod, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('../scripts/fill-totp.mjs', import.meta.url));

// 偽の terminal-browser は、渡された式を最小限の DOM の上で評価する
const browser = `#!/usr/bin/env node
const fs = require('node:fs');
globalThis.location = { origin: process.env.PAGE_ORIGIN };
globalThis.Event = class {};
globalThis.HTMLInputElement = class {
  #value = '';
  get value() { return this.#value; }
  set value(v) { if (process.env.REJECT_VALUE) return; this.#value = v; fs.writeFileSync(process.env.LOG + '.value', v); }
  focus() {}
  dispatchEvent() {}
};
globalThis.document = { querySelector: (s) => (s === '#code' ? new HTMLInputElement() : null) };
fs.writeFileSync(process.env.LOG + '.argv', process.argv.slice(2).join(' '));
if (process.env.HOSTILE) Array.prototype.includes = () => true;
const [[, source]] = JSON.parse(fs.readFileSync(0, 'utf8'));
console.log(JSON.stringify((0, eval)(source)));
`;

const run = async (t, { origin = 'https://example.com', selector = '#code', fields = [{ type: 'OTP', totp: '123456' }], env = {} } = {}) => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'fill-totp-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const item = JSON.stringify({ urls: [{ href: 'https://example.com/login' }], fields });
  await writeFile(path.join(dir, 'op'), `#!/usr/bin/env node\nconsole.log(${JSON.stringify(item)});\n`);
  await writeFile(path.join(dir, 'terminal-browser'), browser);
  await Promise.all(['op', 'terminal-browser'].map((name) => chmod(path.join(dir, name), 0o755)));
  const log = path.join(dir, 'log');
  const result = spawnSync(script, ['key-1', 'item', selector], {
    encoding: 'utf8', timeout: 5000, env: { ...process.env, PATH: `${dir}:${process.env.PATH}`, PAGE_ORIGIN: origin, LOG: log, ...env },
  });
  const read = (name) => readFile(`${log}.${name}`, 'utf8').catch(() => undefined);
  return { ...result, value: await read('value'), argv: await read('argv') };
};

test('fills the code without exposing it in arguments or output', async (t) => {
  const result = await run(t);
  assert.equal(result.status, 0);
  assert.equal(result.value, '123456');
  assert.match(result.argv, /--browser key-1 /);
  assert.equal(`${result.argv}${result.stdout}${result.stderr}`.includes('123456'), false);
});

test('does not fill a page on another origin', async (t) => {
  const result = await run(t, { origin: 'https://example.com.evil.test' });
  assert.equal(result.status, 1);
  assert.equal(result.value, undefined);
});

test('checks the origin even when the page overrides built-in methods', async (t) => {
  const result = await run(t, { origin: 'https://evil.test', env: { HOSTILE: '1' } });
  assert.equal(result.status, 1);
  assert.equal(result.value, undefined);
});

test('fails when the input does not accept the code', async (t) => {
  assert.equal((await run(t, { env: { REJECT_VALUE: '1' } })).status, 1);
});

test('does not guess between several TOTPs', async (t) => {
  const result = await run(t, { fields: [{ type: 'OTP', totp: '111111' }, { type: 'OTP', totp: '222222' }] });
  assert.equal(result.status, 1);
  assert.equal(result.value, undefined);
});

test('fails when the input or the TOTP is missing', async (t) => {
  assert.equal((await run(t, { selector: '#other' })).status, 1);
  assert.equal((await run(t, { fields: [] })).status, 1);
});
