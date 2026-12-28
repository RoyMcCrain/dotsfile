#!/usr/bin/env node
import { execFileSync } from 'node:child_process';

const protocol = 'agent-browser.plugin.v1';

const failure = (userMessage) => ({ protocol, success: false, userMessage });

const httpUrl = (value) => {
  try {
    const url = new URL(value);
    return ['http:', 'https:'].includes(url.protocol) ? url : undefined;
  } catch {
    return undefined;
  }
};

// 1Password の URL はスキームが省略されることがある
const itemUrl = (href = '') => httpUrl(/^[a-z][a-z\d+.-]*:\/\//i.test(href) ? href : `https://${href}`);

const getItem = (request) => {
  const item = request?.itemRef ?? request?.profileName;
  if (!item || item.startsWith('-')) return { error: failure('1Passwordの項目を指定してください。') };
  const args = ['item', 'get', '--format', 'json'];
  if (process.env.TERMINAL_BROWSER_OP_ACCOUNT) args.push('--account', process.env.TERMINAL_BROWSER_OP_ACCOUNT);
  args.push(item);
  try {
    // op は開いたままの標準入力を読み続けるため、必ず閉じる
    const stdout = execFileSync('op', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    return { entry: JSON.parse(stdout) };
  } catch {
    return { error: failure('1Passwordから取得できません。項目名、ロック状態、CLI連携、opのインストールを確認してください。') };
  }
};

const allowedUrls = (entry) => (entry.urls ?? []).map((candidate) => {
  const parsed = itemUrl(candidate.href);
  return parsed ? { parsed, primary: candidate.primary, href: parsed.href } : undefined;
}).filter(Boolean);

const resolveUrl = (requestUrl, urls) => {
  if (requestUrl) {
    const requested = httpUrl(requestUrl);
    if (!requested || !urls.some(({ parsed }) => parsed.origin === requested.origin)) {
      return { error: failure('このURLは1Passwordの項目に登録されていません。') };
    }
    return { url: requested.href };
  }
  const url = urls.find((candidate) => candidate.primary)?.href ?? urls[0]?.href;
  return url ? { url } : { error: failure('1Passwordの項目にログインURLがありません。') };
};

const resolveCredential = (request) => {
  const result = getItem(request);
  if (result.error) return result.error;
  const fields = result.entry.fields ?? [];
  const username = fields.find((field) => field.purpose === 'USERNAME')?.value;
  const password = fields.find((field) => field.purpose === 'PASSWORD')?.value;
  if (!password) return failure('1Passwordの項目にパスワードがありません。');
  const resolved = resolveUrl(request?.url, allowedUrls(result.entry));
  if (resolved.error) return resolved.error;
  return { protocol, success: true, credential: { username, password, url: resolved.url } };
};

const handle = (envelope) => {
  if (envelope?.type === 'plugin.manifest') {
    return { protocol, success: true, manifest: { name: '1password', capabilities: ['credential.read'] } };
  }
  if (envelope?.type === 'credential.resolve') return resolveCredential(envelope.request);
  return { protocol, success: false, error: 'unsupported request type' };
};

let input = '';
process.stdin.setEncoding('utf8');
for await (const chunk of process.stdin) input += chunk;
try {
  process.stdout.write(`${JSON.stringify(handle(JSON.parse(input)))}\n`);
} catch {
  process.stdout.write(`${JSON.stringify(failure('1Passwordの項目を確認してください。'))}\n`);
}
