// サブドメインの許可リストを読む。設定が不正なら undefined を返し、呼び出し側は実行を止める
import { readFileSync } from 'node:fs';

const ENTRY_FIELDS = ['appOrigin', 'subdomainOrigin', 'loginPath'];
const ENTRY_KEYS = [...ENTRY_FIELDS, 'githubPr'];
const GITHUB_PR_FIELDS = ['repo', 'workflow', 'check', 'comment'];
const PLACEHOLDER = '{value}';
// {value} の後に2ラベル以上を求める。ポート番号や、値によって別ドメインになる app-{value}.com を許可しないため
const ORIGIN_PATTERN = /^https:\/\/(?:[a-z0-9-]+\.)*[a-z0-9-]*\{value\}[a-z0-9-]*(?:\.[a-z0-9-]+){2,}(?::\d+)?$/;
const VALUE_PATTERN = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/;

const isObject = (value) => value !== null && typeof value === 'object';
const isText = (value) => typeof value === 'string' && value.trim() !== '';
const hasOnlyKeys = (object, keys) => Object.keys(object).every((key) => keys.includes(key));
const hasOnce = (text, token) => text.split(token).length === 2;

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

// 未知のキーを拒否するのは、githubPR のような誤記で PR 照合が黙って省かれるのを防ぐため
const isValidEntry = (entry) => isObject(entry) && ENTRY_FIELDS.every((field) => isText(entry[field])) && hasOnlyKeys(entry, ENTRY_KEYS);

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

const isValidGithubPrConfig = (githubPr) => isObject(githubPr) && hasOnlyKeys(githubPr, GITHUB_PR_FIELDS)
  && GITHUB_PR_FIELDS.every((field) => isText(githubPr[field])) && isGithubRepo(githubPr.repo)
  && hasOnce(githubPr.comment, '{sha}') && hasOnce(githubPr.comment, '{origin}');

// PR 番号は先頭0なしの正の整数だけ。GitHub の PR 番号として扱える範囲に限る
const isPrNumber = (value) => /^[1-9][0-9]*$/.test(value) && Number.isSafeInteger(Number(value));

// githubPr がある項目だけ、値を PR 番号として検証する
const isValidGithubPr = (entry, value) => !Object.hasOwn(entry, 'githubPr') || (isValidGithubPrConfig(entry.githubPr) && isPrNumber(value));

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

const toSubdomain = (entry, value) => {
  const origin = entry.subdomainOrigin.replace(PLACEHOLDER, () => value);
  return {
    appOrigin: entry.appOrigin, origin, loginUrl: origin + entry.loginPath, githubPr: entry.githubPr,
  };
};

const isSafeSubdomain = (entry, subdomain) => isHttpsOrigin(entry.appOrigin)
  && isHttpsOrigin(subdomain.origin) && isLoginPath(entry.loginPath, subdomain.origin);

// 値は英小文字、数字、ハイフンだけで、63文字以下。ドメインのラベルとして扱える範囲に限る
export const isSubdomainValue = (value) => VALUE_PATTERN.test(value) && value.length <= 63;

export const readSubdomain = (name, value) => {
  const entry = findEntry(readConfig(), name);
  if (!isValidEntry(entry) || !ORIGIN_PATTERN.test(entry.subdomainOrigin)) return undefined;
  if (!isValidGithubPr(entry, value)) return undefined;
  const subdomain = toSubdomain(entry, value);
  return isSafeSubdomain(entry, subdomain) ? subdomain : undefined;
};
