import test from 'node:test';
import assert from 'node:assert/strict';
import { chmod, mkdtemp, mkdir, writeFile, rm, readFile } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('../scripts/op-credentials.mjs', import.meta.url));
const fixture = { fields: [{ purpose: 'USERNAME', value: 'dummy-user' }, { purpose: 'PASSWORD', value: 'dummy-password' }], urls: [{ href: 'https://example.com/login', primary: true }] };

const setup = async (opBody) => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'op-plugin-'));
  const bin = path.join(dir, 'bin');
  await mkdir(bin);
  const argvPath = path.join(dir, 'argv.json');
  await writeFile(path.join(bin, 'op'), `#!/usr/bin/env node\nconst fs=require('node:fs'); fs.readFileSync(0); fs.writeFileSync(${JSON.stringify(argvPath)},JSON.stringify(process.argv.slice(2)));\n${opBody}\n`);
  await chmod(path.join(bin, 'op'), 0o755);
  return { dir, bin, argvPath };
};

const invoke = (fixtureEnv, envelope) => spawnSync(script, { input: JSON.stringify(envelope), encoding: 'utf8', timeout: 5000, env: { ...process.env, PATH: `${fixtureEnv.bin}:${process.env.PATH}`, TERMINAL_BROWSER_OP_ACCOUNT: fixtureEnv.account ?? '' } });
const successfulOp = `process.stdout.write(${JSON.stringify(JSON.stringify(fixture))})`;

test('resolves credentials and includes account only when configured', async (t) => {
  const env = await setup(successfulOp);
  t.after(() => rm(env.dir, { recursive: true, force: true }));
  const result = invoke(env, { type: 'credential.resolve', request: { profileName: 'personal' } });
  assert.equal(result.status, 0);
  assert.deepEqual(JSON.parse(result.stdout).credential, { username: 'dummy-user', password: 'dummy-password', url: 'https://example.com/login' });
  assert.deepEqual(JSON.parse(await readFile(env.argvPath, 'utf8')), ['item', 'get', '--format', 'json', 'personal']);
  env.account = 'work';
  invoke(env, { type: 'credential.resolve', request: { itemRef: 'entry' } });
  assert.deepEqual(JSON.parse(await readFile(env.argvPath, 'utf8')), ['item', 'get', '--format', 'json', '--account', 'work', 'entry']);
});

test('refuses a different origin without returning the password', async (t) => {
  const env = await setup(successfulOp);
  t.after(() => rm(env.dir, { recursive: true, force: true }));
  const result = invoke(env, { type: 'credential.resolve', request: { itemRef: 'entry', url: 'https://other.example/' } });
  assert.equal(JSON.parse(result.stdout).success, false);
  assert.equal(result.stdout.includes('dummy-password'), false);
  assert.match(JSON.parse(result.stdout).userMessage, /HTTPS.*追加/);
  assert.equal(result.stdout.includes('other.example'), false);
});

test('matches a registered URL without a scheme but with a port', async (t) => {
  const item = { ...fixture, urls: [{ href: 'example.com:8443' }] };
  const env = await setup(`process.stdout.write(${JSON.stringify(JSON.stringify(item))})`);
  t.after(() => rm(env.dir, { recursive: true, force: true }));
  const result = invoke(env, { type: 'credential.resolve', request: { itemRef: 'entry', url: 'https://example.com:8443/login' } });
  assert.equal(JSON.parse(result.stdout).credential.url, 'https://example.com:8443/login');
});

test('refuses a requested URL that is not http(s)', async (t) => {
  const env = await setup(successfulOp);
  t.after(() => rm(env.dir, { recursive: true, force: true }));
  const result = invoke(env, { type: 'credential.resolve', request: { itemRef: 'entry', url: 'mailto:user@example.com' } });
  assert.equal(JSON.parse(result.stdout).success, false);
});

test('accepts a registered URL without a scheme whose query holds another URL', async (t) => {
  const item = { ...fixture, urls: [{ href: 'example.com/login?next=https://example.com/home' }] };
  const env = await setup(`process.stdout.write(${JSON.stringify(JSON.stringify(item))})`);
  t.after(() => rm(env.dir, { recursive: true, force: true }));
  const result = invoke(env, { type: 'credential.resolve', request: { itemRef: 'entry' } });
  assert.equal(JSON.parse(result.stdout).credential.url, 'https://example.com/login?next=https://example.com/home');
});

test('hides op stderr and rejects missing URL and option-like item references', async (t) => {
  const env = await setup(`process.stderr.write('secret stderr'); process.exit(1)`);
  t.after(() => rm(env.dir, { recursive: true, force: true }));
  const result = invoke(env, { type: 'credential.resolve', request: { itemRef: 'entry' } });
  assert.equal(result.stdout.includes('secret stderr'), false);
  assert.equal(JSON.parse(result.stdout).success, false);
  const noUrl = await setup(`process.stdout.write(${JSON.stringify(JSON.stringify({ ...fixture, urls: [] }))})`);
  t.after(() => rm(noUrl.dir, { recursive: true, force: true }));
  assert.match(JSON.parse(invoke(noUrl, { type: 'credential.resolve', request: { itemRef: 'entry' } }).stdout).userMessage, /URL/);
  await rm(env.argvPath, { force: true });
  const refused = invoke(env, { type: 'credential.resolve', request: { itemRef: '-bad' } });
  assert.equal(await readFile(env.argvPath, 'utf8').then(() => true, () => false), false);
  assert.match(JSON.parse(refused.stdout).userMessage, /項目/);
});
