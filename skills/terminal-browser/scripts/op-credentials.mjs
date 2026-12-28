#!/usr/bin/env node
import { httpUrl, itemUrls, readItem, unregisteredSite } from './op-item.mjs';

const protocol = 'agent-browser.plugin.v1';

const failure = (userMessage) => ({ protocol, success: false, userMessage });

const getItem = (request) => {
  const item = request?.itemRef ?? request?.profileName;
  if (!item || item.startsWith('-')) return { error: failure('1Passwordの項目を指定してください。') };
  try {
    return { entry: readItem(item) };
  } catch {
    return { error: failure('1Passwordから取得できません。項目名、ロック状態、CLI連携、opのインストールを確認してください。') };
  }
};

const resolveUrl = (requestUrl, urls) => {
  if (requestUrl) {
    const requested = httpUrl(requestUrl);
    if (!requested || !urls.some(({ origin }) => origin === requested.origin)) {
      return { error: failure(unregisteredSite) };
    }
    return { url: requested.href };
  }
  const url = urls[0]?.href;
  return url ? { url } : { error: failure('1Passwordの項目にログインURLがありません。') };
};

const resolveCredential = (request) => {
  const result = getItem(request);
  if (result.error) return result.error;
  const fields = result.entry.fields ?? [];
  const username = fields.find((field) => field.purpose === 'USERNAME')?.value;
  const password = fields.find((field) => field.purpose === 'PASSWORD')?.value;
  if (!password) return failure('1Passwordの項目にパスワードがありません。');
  const resolved = resolveUrl(request?.url, itemUrls(result.entry));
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
