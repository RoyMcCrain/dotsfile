#!/usr/bin/env node
// 1Password の TOTP を入力欄に入れる。送信はしない。
import { execFileSync } from 'node:child_process';
import { itemUrls, readItem } from './op-item.mjs';

const fail = (message) => {
  console.error(message);
  process.exit(1);
};

// ページ内で実行される。照合と入力の間に別サイトへ移動されないよう、1回の評価で両方行う
const fillInPage = (origins, selector, code) => {
  // ページは includes などの組み込みメソッドを書き換えられるため、照合には演算子だけを使う
  let allowed = false;
  for (let i = 0; i < origins.length; i += 1) allowed ||= origins[i] === location.origin;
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

const [key, item, selector] = process.argv.slice(2);
if (!key || !item || !selector || item.startsWith('-')) fail('使い方: fill-totp.mjs <key> <item> <selector>');

const entry = readEntry(item);
const codes = (entry.fields ?? []).filter(({ type, totp }) => type === 'OTP' && totp);
if (codes.length !== 1) fail(`1Passwordの項目にTOTPが${codes.length}個あります。1個だけの項目を指定してください。`);

const args = [itemUrls(entry).map(({ origin }) => origin), selector, codes[0].totp].map((value) => JSON.stringify(value));
const result = runInPage(key, `(${fillInPage})(${args.join(',')})`);
if (result.includes('totp:origin')) fail('開いているページは、1Passwordの項目に登録されたサイトではありません。');
if (result.includes('totp:missing')) fail('入力できるコード欄が見つかりません。');
if (!result.includes('totp:filled')) fail('コードを入力できませんでした。');
console.log('TOTPを入力しました。');
