import { parseCommitAddress, parseRepositoryAddress } from '../integrations/githubClient.js';

const passed = (detail) => ({ result: 'passed', detail });
const failed = (detail) => ({ result: 'failed', detail });
const unavailable = (detail) => ({ result: 'unavailable', detail });

const maxPatch = 12_000;
const hidden = {
  status: 'not_found',
  problem:
    'GitHub does not show this repository or commit. It may be private, deleted or misspelled.',
};

export async function inspectCommit(address, { github, account }) {
  const target = parseCommitAddress(address);
  if (!target) return { status: 'not_found', problem: 'This is not a GitHub commit address.' };
  const base = `/repos/${target.owner}/${target.repository}`;
  const repository = await github.get(base, account?.token);
  if (!repository.data) return hidden;
  const { data: commit, more } = await github.get(`${base}/commits/${target.sha}`, account?.token);
  if (!commit) return hidden;

  const files = commit.files ?? [];
  let patch = '';
  for (const file of files) {
    if (patch.length >= maxPatch) break;
    if (file.patch) patch += `--- ${file.filename}\n${file.patch}\n`;
  }
  return {
    status: 'found',
    sha: commit.sha,
    repository: repository.data.full_name,
    private: repository.data.private === true,
    message: String(commit.commit.message ?? '').slice(0, 1000),
    authoredAt: commit.commit.author?.date ?? null,
    committedAt: commit.commit.committer?.date ?? null,
    author: commit.author?.login ?? commit.commit.author?.name ?? null,
    signed: commit.commit.verification?.verified === true,
    // null means that no account is linked, so nothing is known
    byLinkedAccount: account
      ? commit.author
        ? String(commit.author.id) === account.id
        : false
      : null,
    additions: commit.stats?.additions ?? 0,
    deletions: commit.stats?.deletions ?? 0,
    files: files.slice(0, 100).map((file) => ({ path: file.filename, change: file.status })),
    fileCount: files.length,
    truncated: more === true || files.length >= 300 || patch.length >= maxPatch,
    patch: patch.slice(0, maxPatch),
  };
}

export async function inspectRepository(address, { github, account, since }) {
  const target = parseRepositoryAddress(address);
  if (!target) return { status: 'not_found', problem: 'This is not a GitHub repository address.' };
  const base = `/repos/${target.owner}/${target.repository}`;
  const { data: repository } = await github.get(base, account?.token);
  if (!repository) return hidden;
  const query = new URLSearchParams({ per_page: '100', since: new Date(since).toISOString() });
  // An empty repository answers with an error status
  const { data: commits, more } = await github.get(`${base}/commits?${query}`, account?.token);
  const list = commits ?? [];
  return {
    status: 'found',
    repository: repository.full_name,
    private: repository.private === true,
    description: String(repository.description ?? '').slice(0, 300),
    language: repository.language ?? null,
    createdAt: repository.created_at,
    pushedAt: repository.pushed_at,
    since: new Date(since).toISOString(),
    commitsSince: list.length,
    linkedCommitsSince: account
      ? list.filter((commit) => String(commit.author?.id) === account.id).length
      : null,
    truncated: more === true,
    recent: list.slice(0, 20).map((commit) => ({
      sha: commit.sha.slice(0, 10),
      message: String(commit.commit.message).split('\n')[0].slice(0, 160),
      date: commit.commit.committer?.date ?? null,
    })),
  };
}

export function checkGithub(check, facts, { taskCreatedAt }) {
  if (facts.status !== 'found') return failed(facts.problem);
  if (check.kind === 'github_activity') {
    if (check.linkedAuthor && facts.linkedCommitsSince === null) {
      return unavailable('Link your GitHub account so that the author can be checked.');
    }
    const count = check.linkedAuthor ? facts.linkedCommitsSince : facts.commitsSince;
    const wording = `${count} commits since the task was created`;
    return count >= check.commits
      ? passed(`The repository has ${wording}.`)
      : failed(`The repository has ${wording}; ${check.commits} are needed.`);
  }

  if (check.linkedAuthor) {
    if (facts.byLinkedAccount === null) {
      return unavailable('Link your GitHub account so that the author can be checked.');
    }
    if (!facts.byLinkedAccount) return failed('The commit is not linked to your GitHub account.');
  }
  if (check.afterTaskCreated) {
    // A few minutes of difference between clocks are normal
    const limit = new Date(taskCreatedAt).getTime() - 10 * 60_000;
    if (!facts.committedAt || Date.parse(facts.committedAt) < limit) {
      return failed('The commit is older than the task.');
    }
  }
  if (check.path) {
    const wanted = check.path.toLowerCase();
    const found = facts.files.some((file) => file.path.toLowerCase().includes(wanted));
    if (!found) {
      return facts.truncated
        ? unavailable(
            `Not every changed file could be read, and "${check.path}" was not among them.`,
          )
        : failed(`The commit does not change "${check.path}".`);
    }
  }
  return passed(`The commit ${facts.sha.slice(0, 7)} exists and matches the checked details.`);
}
