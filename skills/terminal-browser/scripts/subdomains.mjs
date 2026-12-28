// サブドメインの許可リストを読む。設定が不正なら undefined を返し、呼び出し側は実行を止める
import { readFileSync } from 'node:fs';

const FIELDS = ['appOrigin', 'repo', 'subdomainOrigin', 'loginPath', 'workflow', 'check'];
const PLACEHOLDER = '{number}';

const isObject = (value) => value !== null && typeof value === 'object';
const isText = (value) => typeof value === 'string' && value.trim() !== '';

// パスは固定する。環境変数や引数で変えられると、許可を迂回できるため
const readConfig = () => {
  try {
    return JSON.parse(readFileSync(new URL('../subdomains.local.json', import.meta.url), 'utf8'));
  } catch {
    return undefined;
  }
};

// 継承された名前（constructor など）を許可しないため、own property だけを見る
const findEntry = (config, name) => {
  if (!isObject(config) || !Object.hasOwn(config, name)) return undefined;
  return config[name];
};

const isValidEntry = (entry) => isObject(entry) && FIELDS.every((field) => isText(entry[field]));

// URL は * を含むホスト名も通すため、ワイルドカードは明示的に拒否する
const isHttpsOrigin = (value) => {
  try {
    const url = new URL(value);
    return url.protocol === 'https:' && url.origin === value && !value.includes('*');
  } catch {
    return false;
  }
};

// ホストを省くと GH_HOST 次第で別のサーバーの同名リポジトリを照合するため、github.com に固定する
const isGithubRepo = (value) => /^github\.com\/[\w.-]+\/[\w.-]+$/.test(value);

// パスだけを許可し、別オリジンへの書き換えを防ぐ
const isLoginPath = (loginPath, origin) => {
  if (!loginPath.startsWith('/') || /[?#]/.test(loginPath)) return false;
  try {
    const url = new URL(loginPath, origin);
    return url.origin === origin && url.pathname === loginPath;
  } catch {
    // 未捕捉の例外には設定の値が含まれる
    return false;
  }
};

const toSubdomain = (entry, prNumber) => {
  const origin = entry.subdomainOrigin.replace(PLACEHOLDER, String(prNumber));
  return {
    appOrigin: entry.appOrigin, repo: entry.repo, origin, loginUrl: origin + entry.loginPath, workflow: entry.workflow, check: entry.check,
  };
};

const isSafeSubdomain = (entry, subdomain) => isGithubRepo(entry.repo) && isHttpsOrigin(entry.appOrigin)
  && isHttpsOrigin(subdomain.origin) && isLoginPath(entry.loginPath, subdomain.origin);

export const readSubdomain = (name, prNumber) => {
  const entry = findEntry(readConfig(), name);
  if (!isValidEntry(entry) || entry.subdomainOrigin.split(PLACEHOLDER).length !== 2) return undefined;
  const subdomain = toSubdomain(entry, prNumber);
  return isSafeSubdomain(entry, subdomain) ? subdomain : undefined;
};
