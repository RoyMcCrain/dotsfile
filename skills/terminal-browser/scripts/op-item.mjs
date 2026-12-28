import { execFileSync } from 'node:child_process';

export const unregisteredSite = 'このサイトは1Passwordの項目に登録されていません。接続先と項目が正しいと確認できた場合だけ、このHTTPSサイトを追加するか利用者に相談してください。';

export const httpUrl = (value) => {
  try {
    const url = new URL(value);
    return ['http:', 'https:'].includes(url.protocol) ? url : undefined;
  } catch {
    return undefined;
  }
};

// 1Password の URL はスキームが省略されることがある
const itemUrl = (href = '') => httpUrl(/^[a-z][a-z\d+.-]*:\/\//i.test(href) ? href : `https://${href}`);

// primary の URL を先頭にする
export const itemUrls = (entry) => (entry.urls ?? [])
  .toSorted((a, b) => Number(b.primary ?? false) - Number(a.primary ?? false))
  .map(({ href }) => itemUrl(href))
  .filter(Boolean);

export const readItem = (item) => {
  const account = process.env.TERMINAL_BROWSER_OP_ACCOUNT;
  const args = ['item', 'get', '--format', 'json', ...(account ? ['--account', account] : []), item];
  // op は開いたままの標準入力を読み続けるため、必ず閉じる
  return JSON.parse(execFileSync('op', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }));
};
