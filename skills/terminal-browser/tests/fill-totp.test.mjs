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
const preview = `## Preview URL\r\nPreview is now available for this PR (commit: ${sha})\r\nhttps://pr-1234.mirai-crm.dev\r\n`;
const check = { name: 'deploy-web-pr', workflowName: 'Build and Deploy - Web', status: 'COMPLETED', conclusion: 'SUCCESS' };
const approvedPr = {
  number: 1234, state: 'OPEN', isCrossRepository: false, headRefOid: sha,
  comments: [{ author: { login: 'github-actions' }, body: preview }],
  statusCheckRollup: [check],
};
const previewOrigin = 'https://pr-1234.mirai-crm.dev';
const crmItem = [{ href: 'https://app.mirai-crm.dev/login', primary: true }];
const previewArgs = ['--crm-pr', '1234'];

const run = async (t, { origin = 'https://example.com', pagePath = '/login', selector = '#code', fields = [{ type: 'OTP', totp: '123456' }], urls = [{ href: 'https://example.com/login' }], args = [], pr = approvedPr, env = {} } = {}) => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'fill-totp-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const item = JSON.stringify({ urls, fields });
  const log = path.join(dir, 'log');
  await writeFile(path.join(dir, 'op'), `#!/usr/bin/env node\nconsole.log(${JSON.stringify(item)});\n`);
  await writeFile(path.join(dir, 'terminal-browser'), browser);
  await writeFile(path.join(dir, 'gh'), gh);
  await writeFile(`${log}.pr`, JSON.stringify(pr));
  await Promise.all(['op', 'terminal-browser', 'gh'].map((name) => chmod(path.join(dir, name), 0o755)));
  const result = spawnSync(script, ['key-1', 'item', selector, ...args], {
    encoding: 'utf8', timeout: 5000, env: { ...process.env, PATH: `${dir}:${process.env.PATH}`, PAGE_ORIGIN: origin, PAGE_PATH: pagePath, LOG: log, ...env },
  });
  const read = (name) => readFile(`${log}.${name}`, 'utf8').catch(() => undefined);
  return { ...result, value: await read('value'), argv: await read('argv'), gh: await read('gh') };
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

test('fills the TOTP on the approved preview login page without exposing it', async (t) => {
  const result = await run(t, { origin: previewOrigin, urls: crmItem, args: previewArgs });
  assert.equal(result.status, 0);
  assert.equal(result.value, '123456');
  assert.equal(result.gh, 'pr view 1234 --repo github.com/zero-color/crm --json number,state,isCrossRepository,headRefOid,comments,statusCheckRollup');
  assert.equal(`${result.argv}${result.gh}${result.stdout}${result.stderr}`.includes('123456'), false);
});

test('does not use the preview origin without --crm-pr', async (t) => {
  const result = await run(t, { origin: previewOrigin, urls: crmItem });
  assert.equal(result.status, 1);
  assert.equal(result.value, undefined);
  assert.equal(result.gh, undefined);
});

test('rejects other origins in PR mode, including the app and lookalike hosts', async (t) => {
  for (const origin of ['https://app.mirai-crm.dev', 'https://pr-1235.mirai-crm.dev', 'https://pr-1234.mirai-crm.dev.evil.test', 'https://pr-1234-mirai-crm.dev', 'http://pr-1234.mirai-crm.dev']) {
    const result = await run(t, { origin, urls: crmItem, args: previewArgs });
    assert.equal(result.status, 1, origin);
    assert.equal(result.value, undefined, origin);
  }
});

test('rejects other paths on the approved preview origin', async (t) => {
  for (const pagePath of ['/', '/login/', '/logout', '/Login']) {
    const result = await run(t, { origin: previewOrigin, pagePath, urls: crmItem, args: previewArgs });
    assert.equal(result.status, 1, pagePath);
    assert.equal(result.value, undefined, pagePath);
    assert.doesNotMatch(result.stderr, /追加/);
  }
});

test('rejects a PR when the item has no https CRM app origin', async (t) => {
  for (const href of ['https://example.com/login', 'http://app.mirai-crm.dev/login', 'https://app.mirai-crm.dev.evil.test/login']) {
    const result = await run(t, { origin: previewOrigin, urls: [{ href }], args: previewArgs });
    assert.equal(result.status, 1, href);
    assert.equal(result.value, undefined, href);
  }
});

test('rejects malformed PR arguments before calling gh', async (t) => {
  const invalid = [
    ['--crm-pr'], ['--crm-pr', ''], ['--crm-pr', '0'], ['--crm-pr', '01234'], ['--crm-pr', '12a'], ['--crm-pr', '-1'],
    ['--crm-pr', '1.5'], ['--crm-pr', '+1234'], ['--crm-pr', 'https://pr-1234.mirai-crm.dev'], ['--crm-pr', '99999999999999999999'],
    ['--pr', '1234'], ['--crm-pr', '1234', '--crm-pr', '1235'], ['--crm-pr', '1234', 'extra'],
  ];
  for (const args of invalid) {
    const result = await run(t, { origin: previewOrigin, urls: crmItem, args });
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
    { comments: [{ ...approvedPr.comments[0], author: { login: 'some-user' } }] },
    { comments: [{ ...approvedPr.comments[0], body: `${preview}extra` }] },
    { comments: [{ ...approvedPr.comments[0], body: preview.replace('1234', '1235') }] },
    { comments: [{ ...approvedPr.comments[0], body: preview.replaceAll(sha, 'c'.repeat(40)) }] },
    { comments: [] },
    { statusCheckRollup: [{ ...check, conclusion: 'FAILURE' }] },
    { statusCheckRollup: [{ ...check, status: 'IN_PROGRESS', conclusion: null }] },
    { statusCheckRollup: [{ ...check, workflowName: 'Other workflow' }] },
    { statusCheckRollup: [] },
  ];
  for (const override of rejected) {
    const result = await run(t, { origin: previewOrigin, urls: crmItem, args: previewArgs, pr: { ...approvedPr, ...override } });
    assert.equal(result.status, 1, JSON.stringify(override));
    assert.equal(result.value, undefined, JSON.stringify(override));
  }
});

test('rejects when gh fails and hides its output', async (t) => {
  const result = await run(t, { origin: previewOrigin, urls: crmItem, args: previewArgs, env: { GH_FAIL: '1' } });
  assert.equal(result.status, 1);
  assert.equal(result.value, undefined);
  assert.equal(`${result.stdout}${result.stderr}`.includes('gh secret'), false);
});
