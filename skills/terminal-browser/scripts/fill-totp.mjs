#!/usr/bin/env node
// 1Password の TOTP を入力欄に入れる。送信はしない。
import { execFileSync } from 'node:child_process';
import { itemUrls, readItem, unregisteredSite } from './op-item.mjs';

const CRM_APP_ORIGIN = 'https://app.mirai-crm.dev';
const CRM_REPO = 'github.com/zero-color/crm';
const CRM_PR_FIELDS = 'number,state,isCrossRepository,headRefOid,comments,statusCheckRollup';
const USAGE = '使い方: fill-totp.mjs <key> <item> <selector> [--crm-pr <number>]';

const fail = (message) => {
  console.error(message);
  process.exit(1);
};

// ページ内で実行される。照合と入力の間に別サイトへ移動されないよう、1回の評価で両方行う
// exactPath が true のときは、オリジンに加えてパスも一致する必要がある
const fillInPage = (pages, exactPath, selector, code) => {
  // ページは includes などの組み込みメソッドを書き換えられるため、照合には演算子だけを使う
  const here = exactPath ? location.origin + location.pathname : location.origin;
  let allowed = false;
  for (let i = 0; i < pages.length; i += 1) allowed ||= pages[i] === here;
  if (!allowed) return 'totp:origin';
  const input = document.querySelector(selector);
  if (!(input instanceof HTMLInputElement) || input.disabled || input.readOnly) return 'totp:missing';
  input.focus();
  // React などは value への直接代入を検知しない
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, code);
  if (input.value !== code) return 'totp:rejected';
  input.dispatchEvent(new Event('input', { bubbles: true }));
  input.dispatchEvent(new Event('change', { bubbles: true }));
  return 'totp:filled';
};

const readEntry = (item) => {
  try {
    return readItem(item);
  } catch {
    return fail('1Passwordから取得できません。項目名、ロック状態、CLI連携、opのインストールを確認してください。');
  }
};

// コードがプロセス一覧に出ないよう、標準入力で渡す
const runInPage = (key, script) => {
  try {
    return execFileSync('terminal-browser', ['action', '--browser', key, '--', 'batch'], {
      input: JSON.stringify([['eval', script]]), encoding: 'utf8', stdio: ['pipe', 'pipe', 'ignore'],
    });
  } catch {
    return fail('ブラウザーを操作できません。keyを確認してください。');
  }
};

const isPrNumber = (value) => /^[1-9][0-9]*$/.test(value) && Number.isSafeInteger(Number(value));

// 位置引数は3個だけ。--crm-pr を付けるときは、承認済みのPR番号を1つだけ続ける
const parseArgs = (args) => {
  const [key, item, selector, ...options] = args;
  if ([key, item, selector].some((value) => !value || value.startsWith('-'))) fail(USAGE);
  if (options.length === 0) return { key, item, selector };
  if (options.length !== 2 || options[0] !== '--crm-pr' || !isPrNumber(options[1])) fail(USAGE);
  return { key, item, selector, prNumber: Number(options[1]) };
};

const previewOrigin = (prNumber) => `https://pr-${prNumber}.mirai-crm.dev`;

// PR のプレビューを案内するBotのコメント。改行はLFに正規化して比較する
const previewComment = (sha, prNumber) => ['## Preview URL', `Preview is now available for this PR (commit: ${sha})`, previewOrigin(prNumber)].join('\n');

const deployPassed = (checks) => {
  const matches = checks.filter(({ name, workflowName }) => name === 'deploy-web-pr' && workflowName === 'Build and Deploy - Web');
  return matches.length === 1 && matches[0].status === 'COMPLETED' && matches[0].conclusion === 'SUCCESS';
};

const hasPreviewComment = (comments, sha, prNumber) => {
  const expected = previewComment(sha, prNumber);
  return comments.some(({ author, body }) => author?.login === 'github-actions' && body.replace(/\r\n/g, '\n').trim() === expected);
};

const isApprovedPr = (pr, prNumber) => pr.number === prNumber && pr.state === 'OPEN' && pr.isCrossRepository === false
  && /^[0-9a-f]{40}$/.test(pr.headRefOid) && deployPassed(pr.statusCheckRollup) && hasPreviewComment(pr.comments, pr.headRefOid, prNumber);

// 読み取り専用で呼ぶ。プロンプトを出さず、出力とエラーは表示しない
const readPr = (prNumber) => JSON.parse(execFileSync('gh', ['pr', 'view', String(prNumber), '--repo', CRM_REPO, '--json', CRM_PR_FIELDS], {
  encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 15000, env: { ...process.env, GH_PROMPT_DISABLED: '1' },
}));

const isAuthorizedPr = (prNumber) => {
  try {
    return isApprovedPr(readPr(prNumber), prNumber);
  } catch {
    return false;
  }
};

// PR モードでは、項目に CRM の開発用オリジンが必要で、ページは PR のログインページだけ許可する
const fillTarget = (origins, prNumber) => {
  if (prNumber === undefined) return { pages: origins, exactPath: false };
  if (!origins.includes(CRM_APP_ORIGIN)) fail('この1Password項目はCRMの開発用サイトに登録されていません。項目を確認してください。');
  return { pages: [`${previewOrigin(prNumber)}/login`], exactPath: true };
};

const { key, item, selector, prNumber } = parseArgs(process.argv.slice(2));
// 承認は TOTP を含む項目を読む前に行う
if (prNumber !== undefined && !isAuthorizedPr(prNumber)) fail('CRMのPRのデプロイを確認できません。PR番号とGitHubのチェック結果を確認してください。');

const entry = readEntry(item);
const codes = (entry.fields ?? []).filter(({ type, totp }) => type === 'OTP' && totp);
if (codes.length !== 1) fail(`1Passwordの項目にTOTPが${codes.length}個あります。1個だけの項目を指定してください。`);

const { pages, exactPath } = fillTarget(itemUrls(entry).map(({ origin }) => origin), prNumber);
const args = [pages, exactPath, selector, codes[0].totp].map((value) => JSON.stringify(value));
const result = runInPage(key, `(${fillInPage})(${args.join(',')})`);
if (result.includes('totp:origin')) {
  fail(prNumber === undefined ? unregisteredSite : '開いているページが指定したPRのログイン画面と一致しません。');
}
if (result.includes('totp:missing')) fail('入力できるコード欄が見つかりません。');
if (!result.includes('totp:filled')) fail('コードを入力できませんでした。');
console.log('TOTPを入力しました。');
