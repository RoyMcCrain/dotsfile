import test from 'node:test';
import assert from 'node:assert/strict';
import { chmod, cp, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptsDir = fileURLToPath(new URL('../scripts', import.meta.url));

// 偽の terminal-browser は、渡された式を最小限の DOM の上で評価する
const browser = `#!/usr/bin/env node
const fs = require('node:fs');
globalThis.location = { origin: process.env.PAGE_ORIGIN, pathname: process.env.PAGE_PATH };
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

// 偽の op は、呼ばれたことを記録してから項目を返す
const op = (item) => `#!/usr/bin/env node
const fs = require('node:fs');
fs.writeFileSync(process.env.LOG + '.op', 'called');
console.log(${JSON.stringify(item)});
`;

// 偽の gh は、設定された PR の JSON を返す。実際の gh は呼ばない
const gh = `#!/usr/bin/env node
const fs = require('node:fs');
fs.writeFileSync(process.env.LOG + '.gh', process.argv.slice(2).join(' '));
if (process.env.GH_FAIL) {
  console.error('gh secret');
  process.exit(1);
}
process.stdout.write(fs.readFileSync(process.env.LOG + '.pr', 'utf8'));
`;

const sha = 'a'.repeat(40);
const githubPr = {
  repo: 'github.com/example-org/example-app', workflow: 'Deploy preview', check: 'deploy-preview', comment: 'Deployed {sha}\n{origin}',
};
const previewFor = (origin) => ({ author: { login: 'github-actions' }, body: `Deployed ${sha}\r\n${origin}\r\n` });
const check = { name: 'deploy-preview', workflowName: 'Deploy preview', status: 'COMPLETED', conclusion: 'SUCCESS' };
const subdomainOrigin = 'https://pr-1234.example.com';
const approvedPr = {
  number: 1234, state: 'OPEN', isCrossRepository: false, headRefOid: sha,
  comments: [previewFor(subdomainOrigin)],
  statusCheckRollup: [check],
};
const appItem = [{ href: 'https://app.example.com/login', primary: true }];
const subdomainArgs = ['--subdomain', 'example', '1234'];
const allowlistError = '許可リスト（subdomains.local.json）に有効な設定がありません。利用者に確認してください。';
const exampleEntry = {
  appOrigin: 'https://app.example.com', subdomainOrigin: 'https://pr-{value}.example.com', loginPath: '/login', githubPr,
};
const plainEntry = { appOrigin: 'https://app.example.com', subdomainOrigin: 'https://{value}.example.com', loginPath: '/sign-in' };
const allowlist = (entry = exampleEntry) => JSON.stringify({ example: entry });

// 各テストは scripts/ を一時ディレクトリにコピーし、そこに許可リストを書いて実行する
const run = async (t, { origin = 'https://example.com', pagePath = '/login', selector = '#code', fields = [{ type: 'OTP', totp: '123456' }], urls = [{ href: 'https://example.com/login' }], args = [], pr = approvedPr, env = {}, config = allowlist() } = {}) => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'fill-totp-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  const log = path.join(dir, 'log');
  await cp(scriptsDir, path.join(dir, 'scripts'), { recursive: true });
  // null のときは許可リストがない状態にする
  if (config !== null) await writeFile(path.join(dir, 'subdomains.local.json'), config);
  await mkdir(bin);
  const item = JSON.stringify({ urls, fields });
  await writeFile(path.join(bin, 'op'), op(item));
  await writeFile(path.join(bin, 'terminal-browser'), browser);
  await writeFile(path.join(bin, 'gh'), gh);
  await writeFile(`${log}.pr`, JSON.stringify(pr));
  await Promise.all(['op', 'terminal-browser', 'gh'].map((name) => chmod(path.join(bin, name), 0o755)));
  const result = spawnSync(path.join(dir, 'scripts', 'fill-totp.mjs'), ['key-1', 'item', selector, ...args], {
    encoding: 'utf8', timeout: 5000, env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, PAGE_ORIGIN: origin, PAGE_PATH: pagePath, LOG: log, ...env },
  });
  const read = (name) => readFile(`${log}.${name}`, 'utf8').catch(() => undefined);
  return { ...result, value: await read('value'), argv: await read('argv'), gh: await read('gh'), op: await read('op') };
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
  assert.match(result.stderr, /HTTPS.*追加/);
  assert.equal(result.stderr.includes('evil.test'), false);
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

test('fills the TOTP on the approved subdomain login page without exposing it', async (t) => {
  const result = await run(t, { origin: subdomainOrigin, urls: appItem, args: subdomainArgs });
  assert.equal(result.status, 0);
  assert.equal(result.value, '123456');
  assert.equal(result.gh, 'pr view 1234 --repo github.com/example-org/example-app --json number,state,isCrossRepository,headRefOid,comments,statusCheckRollup');
  assert.equal(`${result.argv}${result.gh}${result.stdout}${result.stderr}`.includes('123456'), false);
});

test('fills the TOTP on an allowed subdomain without githubPr and without calling gh', async (t) => {
  const result = await run(t, { origin: 'https://staging.example.com', pagePath: '/sign-in', urls: appItem, args: ['--subdomain', 'example', 'staging'], config: allowlist(plainEntry) });
  assert.equal(result.status, 0);
  assert.equal(result.value, '123456');
  assert.equal(result.gh, undefined);
});

test('rejects another value, path, or item for an allowed subdomain without githubPr', async (t) => {
  const options = { origin: 'https://staging.example.com', pagePath: '/sign-in', urls: appItem, args: ['--subdomain', 'example', 'staging'], config: allowlist(plainEntry) };
  const otherValue = await run(t, { ...options, origin: 'https://prod.example.com' });
  const otherPath = await run(t, { ...options, pagePath: '/login' });
  const otherItem = await run(t, { ...options, urls: [{ href: 'https://app.example.net/login' }] });
  for (const result of [otherValue, otherPath, otherItem]) {
    assert.equal(result.status, 1);
    assert.equal(result.value, undefined);
  }
});

test('rejects invalid subdomain values before calling gh or op', async (t) => {
  const invalid = ['a.b', '-a', 'A', 'evil.test/', 'a'.repeat(64), ''];
  for (const value of invalid) {
    const result = await run(t, { urls: appItem, args: ['--subdomain', 'example', value], config: allowlist(plainEntry) });
    assert.equal(result.status, 1, value);
    assert.equal(result.op, undefined, value);
    assert.equal(result.gh, undefined, value);
    assert.equal(result.value, undefined, value);
  }
});

test('fills a registered site without an allowlist', async (t) => {
  const result = await run(t, { config: null });
  assert.equal(result.status, 0);
  assert.equal(result.value, '123456');
});

test('uses only the named allowlist entry', async (t) => {
  const other = {
    ...exampleEntry, appOrigin: 'https://app.example.net', subdomainOrigin: 'https://pr-{value}.example.net', githubPr: { ...githubPr, repo: 'github.com/example-org/other-app' },
  };
  const origin = 'https://pr-1234.example.net';
  const pr = { ...approvedPr, comments: [previewFor(origin)] };
  const options = { origin, pr, config: JSON.stringify({ example: exampleEntry, other }), args: ['--subdomain', 'other', '1234'] };

  const matched = await run(t, { ...options, urls: [{ href: 'https://app.example.net/login' }] });
  const mismatched = await run(t, { ...options, urls: appItem });

  assert.equal(matched.value, '123456');
  assert.match(matched.gh, /--repo github\.com\/example-org\/other-app /);
  assert.equal(mismatched.status, 1);
  assert.equal(mismatched.value, undefined);
});

test('does not use the subdomain origin without --subdomain', async (t) => {
  const result = await run(t, { origin: subdomainOrigin, urls: appItem });
  assert.equal(result.status, 1);
  assert.equal(result.value, undefined);
  assert.equal(result.gh, undefined);
});

test('rejects other origins in subdomain mode, including the app and lookalike hosts', async (t) => {
  for (const origin of ['https://app.example.com', 'https://pr-1235.example.com', 'https://pr-1234.example.com.evil.test', 'https://pr-1234-example.com', 'http://pr-1234.example.com']) {
    const result = await run(t, { origin, urls: appItem, args: subdomainArgs });
    assert.equal(result.status, 1, origin);
    assert.equal(result.value, undefined, origin);
  }
});

test('rejects other paths on the approved subdomain origin', async (t) => {
  for (const pagePath of ['/', '/login/', '/logout', '/Login']) {
    const result = await run(t, { origin: subdomainOrigin, pagePath, urls: appItem, args: subdomainArgs });
    assert.equal(result.status, 1, pagePath);
    assert.equal(result.value, undefined, pagePath);
    assert.doesNotMatch(result.stderr, /追加/);
  }
});

test('rejects a subdomain when the item has no https app origin', async (t) => {
  for (const href of ['https://example.com/login', 'http://app.example.com/login', 'https://app.example.com.evil.test/login']) {
    const result = await run(t, { origin: subdomainOrigin, urls: [{ href }], args: subdomainArgs });
    assert.equal(result.status, 1, href);
    assert.equal(result.value, undefined, href);
  }
});

test('rejects a subdomain without a usable allowlist entry before calling gh or op', async (t) => {
  const cases = [
    { config: null },
    { config: '{' },
    { config: allowlist(), args: ['--subdomain', 'other', '1234'] },
    { config: allowlist(), args: ['--subdomain', '__proto__', '1234'] },
    { config: allowlist({ ...exampleEntry, githubPr: { ...githubPr, workflow: undefined } }) },
    { config: allowlist({ ...exampleEntry, subdomainOrigin: 'https://pr.example.com' }) },
    { config: allowlist({ ...exampleEntry, subdomainOrigin: 'https://pr-{value}.example.com/{value}' }) },
    { config: allowlist({ ...exampleEntry, subdomainOrigin: 'https://app.example.com:{value}' }) },
    { config: allowlist({ ...exampleEntry, subdomainOrigin: 'https://app-{value}.com' }) },
    { config: allowlist({ ...exampleEntry, appOrigin: 'http://app.example.com' }) },
    { config: allowlist({ ...exampleEntry, appOrigin: 'https://*.example.com' }) },
    { config: allowlist({ ...exampleEntry, subdomainOrigin: 'https://pr-{value}.*.example.com' }) },
    { config: allowlist({ ...exampleEntry, loginPath: 'login' }) },
    { config: allowlist({ ...exampleEntry, loginPath: '/login?next=/' }) },
    { config: allowlist({ ...exampleEntry, loginPath: '//evil.example.test/login' }) },
    { config: allowlist({ ...exampleEntry, loginPath: '/login/../logout' }) },
    { config: allowlist({ ...exampleEntry, loginPath: '//[' }) },
    { config: allowlist({ ...exampleEntry, githubPr: { ...githubPr, repo: 'example-org/example-app' } }) },
    { config: allowlist({ ...exampleEntry, githubPr: { ...githubPr, repo: 'github.example.test/example-org/example-app' } }) },
    { config: allowlist({ ...plainEntry, githubPR: githubPr }) },
    { config: allowlist({ ...plainEntry, githubPr: null }) },
    { config: allowlist({ ...plainEntry, githubPr: { repo: githubPr.repo, workflow: githubPr.workflow, check: githubPr.check } }) },
    { config: allowlist({ ...exampleEntry, githubPr: { ...githubPr, comment: 'Deployed to {origin}' } }) },
    { config: allowlist({ ...exampleEntry, githubPr: { ...githubPr, comment: 'Deployed {sha} to {origin} {origin}' } }) },
    { config: allowlist({ ...exampleEntry, githubPr: { ...githubPr, extra: 'x' } }) },
    { config: allowlist(exampleEntry), args: ['--subdomain', 'example', 'staging'] },
  ];
  for (const { config, args = subdomainArgs } of cases) {
    const result = await run(t, { config, args, urls: appItem });
    const label = JSON.stringify({ config, args });
    assert.equal(result.status, 1, label);
    assert.equal(result.stderr.trim(), allowlistError, label);
    assert.equal(result.op, undefined, label);
    assert.equal(result.gh, undefined, label);
    assert.equal(result.argv, undefined, label);
    assert.equal(result.value, undefined, label);
  }
});

test('rejects malformed subdomain arguments before calling gh', async (t) => {
  const invalid = [
    ['--subdomain'], ['--subdomain', 'example'], ['--subdomain', 'example', ''], ['--subdomain', 'example', '0'], ['--subdomain', 'example', '01234'],
    ['--subdomain', 'example', '12a'], ['--subdomain', 'example', '-1'], ['--subdomain', 'example', '1.5'], ['--subdomain', 'example', '+1234'],
    ['--subdomain', 'example', 'https://pr-1234.example.com'], ['--subdomain', 'example', '99999999999999999999'],
    ['--pr', 'example', '1234'], ['--subdomain', 'example', '1234', 'extra'],
    ['--subdomain', 'example', '1234', '--subdomain', 'example', '1235'],
  ];
  for (const args of invalid) {
    const result = await run(t, { origin: subdomainOrigin, urls: appItem, args });
    assert.equal(result.status, 1, JSON.stringify(args));
    assert.equal(result.gh, undefined, JSON.stringify(args));
    assert.equal(result.value, undefined, JSON.stringify(args));
  }
});

test('rejects a PR that fails any check on the GitHub data', async (t) => {
  const rejected = [
    { state: 'CLOSED' },
    { isCrossRepository: true },
    { number: 1235 },
    { headRefOid: 'a'.repeat(12) },
    { headRefOid: 'b'.repeat(40) },
    { comments: [{ ...previewFor(subdomainOrigin), author: { login: 'some-user' } }] },
    { comments: [{ ...previewFor(subdomainOrigin), body: `Deployed ${sha}\r\n${subdomainOrigin}\r\nextra` }] },
    { comments: [previewFor('https://pr-1235.example.com')] },
    { comments: [{ ...previewFor(subdomainOrigin), body: `Deployed ${'c'.repeat(40)}\r\n${subdomainOrigin}` }] },
    { comments: [] },
    { statusCheckRollup: [{ ...check, conclusion: 'FAILURE' }] },
    { statusCheckRollup: [{ ...check, status: 'IN_PROGRESS', conclusion: null }] },
    { statusCheckRollup: [{ ...check, workflowName: 'Other workflow' }] },
    { statusCheckRollup: [] },
  ];
  for (const override of rejected) {
    const result = await run(t, { origin: subdomainOrigin, urls: appItem, args: subdomainArgs, pr: { ...approvedPr, ...override } });
    assert.equal(result.status, 1, JSON.stringify(override));
    assert.equal(result.value, undefined, JSON.stringify(override));
  }
});

test('rejects when gh fails and hides its output', async (t) => {
  const result = await run(t, { origin: subdomainOrigin, urls: appItem, args: subdomainArgs, env: { GH_FAIL: '1' } });
  assert.equal(result.status, 1);
  assert.equal(result.value, undefined);
  assert.equal(`${result.stdout}${result.stderr}`.includes('gh secret'), false);
});
