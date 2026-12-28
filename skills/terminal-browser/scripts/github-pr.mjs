// GitHub の PR が、許可したサブドメインのデプロイ済みPRかを読み取り専用で照合する
import { execFileSync } from 'node:child_process';

const PR_FIELDS = 'number,state,isCrossRepository,headRefOid,comments,statusCheckRollup';

// 通知文の {sha} と {origin} を1回の置換で埋める。置換文字列の $ を特殊扱いしないため関数で置換する
const renderComment = (template, sha, origin) => {
  const values = { sha, origin };
  return template.replace(/\{(sha|origin)\}/g, (_, key) => values[key]);
};

const deployPassed = (checks, githubPr) => {
  const matches = checks.filter(({ name, workflowName }) => name === githubPr.check && workflowName === githubPr.workflow);
  return matches.length === 1 && matches[0].status === 'COMPLETED' && matches[0].conclusion === 'SUCCESS';
};

// 改行はLFに正規化して比較する。通知は github-actions のコメントだけを対象にする
const hasDeployComment = (pr, { origin, githubPr }) => {
  const expected = renderComment(githubPr.comment, pr.headRefOid, origin);
  return pr.comments.some(({ author, body }) => author?.login === 'github-actions' && body.replace(/\r\n/g, '\n').trim() === expected);
};

const isApprovedPr = (pr, target) => pr.number === target.prNumber && pr.state === 'OPEN' && pr.isCrossRepository === false
  && /^[0-9a-f]{40}$/.test(pr.headRefOid) && deployPassed(pr.statusCheckRollup, target.githubPr) && hasDeployComment(pr, target);

// 読み取り専用で呼ぶ。プロンプトを出さず、出力とエラーは表示しない
const readPr = (prNumber, repo) => JSON.parse(execFileSync('gh', ['pr', 'view', String(prNumber), '--repo', repo, '--json', PR_FIELDS], {
  encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 15000, env: { ...process.env, GH_PROMPT_DISABLED: '1' },
}));

export const isAuthorizedPr = (prNumber, origin, githubPr) => {
  try {
    return isApprovedPr(readPr(prNumber, githubPr.repo), { prNumber, origin, githubPr });
  } catch {
    return false;
  }
};
