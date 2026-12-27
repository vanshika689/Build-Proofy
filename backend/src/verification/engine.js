import { ServiceUnavailable } from '../utils/errors.js';
import { runBrowserChecks } from './browserChecks.js';
import { browserChecks, evidenceTypesForCheck, githubChecks, pageChecks } from './checkSpec.js';
import { decide } from './decision.js';
import { countWords, looksLikeInstructions, readDocument } from './documentText.js';
import { checkGithub, inspectCommit, inspectRepository } from './githubChecks.js';
import { hashDistance, perceptualHash } from './hashes.js';
import { imageForAnalysis, readImageFacts } from './imageFacts.js';
import { describeWordCount, withMeasuredRules } from './measurable.js';
import { reviewEvidence } from './modelReview.js';
import { checkPage, inspectWebsite } from './websiteChecks.js';

const imageTypes = new Set(['screenshot', 'photo']);
const unavailable = (detail) => ({ result: 'unavailable', detail });
const documentProblems = {
  no_text: 'The PDF has no readable text. It may be a scan; submit photos of the pages instead.',
  locked: 'The PDF is protected with a password.',
  unreadable: 'The PDF could not be read.',
};

export function createVerificationEngine({
  env,
  database,
  storage,
  textReader,
  inference,
  browser,
  github,
  githubService,
  guard,
  safeFetch,
}) {
  async function saveHash(item, algorithm, value) {
    await database.query(
      `insert into evidence_hashes (evidence_id, user_id, algorithm, value)
       select id, user_id, $2, $3 from evidence where id = $1 and deleted_at is null
       on conflict do nothing`,
      [item.id, algorithm, value],
    );
  }

  // Facts about a file never change, so they are read once and kept with the evidence
  async function readFile(item) {
    const isImage = imageTypes.has(item.type);
    if (item.metadata.facts && !isImage) return { facts: item.metadata.facts };
    const content = await storage.download(item.storage_path);
    if (!content) return { facts: {}, problem: 'The stored file is missing. Submit it again.' };
    let { facts } = item.metadata;
    if (!facts) {
      if (isImage) {
        facts = await readImageFacts(content);
        facts.ocr = await textReader.read(content);
        const hash = await perceptualHash(content);
        if (hash) await saveHash(item, 'phash64', hash);
      } else {
        facts = await readDocument(content, item.mime_type);
      }
      await database.query(
        `update evidence set metadata = jsonb_build_object('facts', $2::jsonb)
         where id = $1 and deleted_at is null`,
        // PostgreSQL text cannot hold this character, which PDFs sometimes contain
        [item.id, JSON.stringify(facts).replaceAll('\\u0000', '')],
      );
    }
    return { facts, image: isImage ? await imageForAnalysis(content) : undefined };
  }

  async function inspect(item, { task, account }) {
    switch (item.type) {
      case 'text':
        return { facts: {}, text: item.text_content };
      case 'document': {
        const { facts, problem } = await readFile(item);
        return { facts, problem: problem ?? documentProblems[facts.status] };
      }
      case 'website': {
        const facts = await inspectWebsite(item.external_url, safeFetch);
        return { facts, problem: facts.problem };
      }
      case 'github_commit': {
        const facts = await inspectCommit(item.external_url, { github, account });
        if (facts.sha) await saveHash(item, 'git_commit', facts.sha);
        return { facts, problem: facts.problem };
      }
      case 'github_repository': {
        const since = task.created_at;
        const facts = await inspectRepository(item.external_url, { github, account, since });
        return { facts, problem: facts.problem };
      }
      default:
        return readFile(item);
    }
  }

  // Looks only at the same user's evidence for other tasks
  async function findReuse(userId, taskId, ids) {
    const { rows } = await database.query(
      `select mine.evidence_id as id, mine.algorithm, mine.value, other.value as other_value
       from evidence_hashes mine
       join evidence_hashes other on other.user_id = mine.user_id and other.algorithm = mine.algorithm
         and (mine.algorithm = 'phash64' or other.value = mine.value)
       join evidence e on e.id = other.evidence_id and e.task_id <> $2
       where mine.user_id = $1 and mine.evidence_id = any($3::uuid[])`,
      [userId, taskId, ids],
    );
    const identical = new Set();
    const similar = new Set();
    for (const row of rows) {
      if (row.algorithm !== 'phash64') identical.add(row.id);
      else if (hashDistance(row.value, row.other_value) <= env.IMAGE_SIMILARITY_DISTANCE) {
        similar.add(row.id);
      }
    }
    for (const id of identical) similar.delete(id);
    return { identical, similar };
  }

  function factLines(item) {
    const { facts } = item;
    const lines = [];
    if (item.problem) lines.push(item.problem);
    if (imageTypes.has(item.type) && facts.width) {
      lines.push(`Image of ${facts.width} x ${facts.height} pixels.`);
      if (facts.takenAt) {
        lines.push(`Its metadata says it was created on ${facts.takenAt.slice(0, 10)}.`);
      } else lines.push('It has no creation date, which is common for screenshots.');
      if (facts.editedWith) lines.push(`Its metadata names the editor ${facts.editedWith}.`);
      const { ocr } = facts;
      if (ocr?.status === 'ok') {
        lines.push(`Text recognition found ${countWords(ocr.text)} words.`);
      } else lines.push('Text recognition did not run, so text was only assessed by the model.');
    } else if (item.type === 'document' && facts.status === 'ok') {
      const pages = facts.pages ? `${facts.pages} pages and ` : '';
      lines.push(`The document has ${pages}${countWords(facts.text)} readable words.`);
      if (facts.truncated) lines.push('Only the first part was read.');
    } else if (item.type === 'text') {
      lines.push(`The text has ${countWords(item.text)} words.`);
    } else if (item.type === 'website' && facts.status === 'loaded') {
      lines.push(`The website answered ${facts.httpStatus} in ${facts.ms} ms.`);
      if (facts.redirects) lines.push(`It redirected ${facts.redirects} times.`);
    } else if (item.type === 'github_commit' && facts.status === 'found') {
      lines.push(
        `The commit changes ${facts.fileCount}${facts.truncated ? ' or more' : ''} files ` +
          `(+${facts.additions}, -${facts.deletions}) and is dated ${facts.committedAt?.slice(0, 10)}.`,
      );
      if (facts.byLinkedAccount === true) {
        lines.push('It is associated with your linked account. That does not prove who wrote it.');
      } else if (facts.byLinkedAccount === false) {
        lines.push('It is not associated with your linked account.');
      }
    } else if (item.type === 'github_repository' && facts.status === 'found') {
      lines.push(
        `The repository has ${facts.commitsSince}${facts.truncated ? ' or more' : ''} commits since the task was created.`,
      );
    }
    return lines;
  }

  async function runInteractions(item, criteria) {
    const answer = (detail) => criteria.map(() => unavailable(detail));
    if (item.facts.status !== 'loaded') return answer('The website could not be opened.');
    if (!item.testing_authorized) {
      return answer('Interactions were not tested, because permission to test was not given.');
    }
    if (!browser.available)
      return answer('Browser testing is not available, so this was not tested.');
    try {
      return await runBrowserChecks({
        runner: browser,
        guard,
        address: item.external_url,
        checks: criteria.map((criterion) => criterion.check),
      });
    } catch (error) {
      if (!(error instanceof ServiceUnavailable)) throw error;
      return answer(
        error.reason === 'quota'
          ? 'The daily browser allowance is used up, so this was not tested.'
          : 'The test browser did not answer, so this was not tested.',
      );
    }
  }

  async function runChecks({ criteria, items, task, checkpoint, saveCheckpoint }) {
    const answers = new Map(criteria.map((criterion) => [criterion.id, []]));
    const add = (criterion, item, answer) =>
      answers.get(criterion.id).push({ ...answer, evidenceId: item.id });

    for (const item of items) {
      const matching = criteria.filter(({ check }) =>
        evidenceTypesForCheck(check).includes(item.type),
      );
      for (const criterion of matching) {
        const { check } = criterion;
        if (pageChecks.has(check.kind)) add(criterion, item, checkPage(check, item.facts));
        else if (githubChecks.has(check.kind)) {
          add(criterion, item, checkGithub(check, item.facts, { taskCreatedAt: task.created_at }));
        } else if (check.kind === 'text_length') {
          if (item.problem) add(criterion, item, unavailable(item.problem));
          else {
            const words = countWords(item.text ?? item.facts.text);
            const min = check.words || null;
            const max = check.maxWords ?? null;
            const enough = !min || words >= min;
            const fits = !max || words <= max;
            const needed = describeWordCount({ min, max });
            const detail = `It has ${words} words; ${needed} are needed.`;
            // A shortened document may have more words than were read
            const unsure = !enough && item.facts.truncated;
            add(criterion, item, {
              result: enough && fits ? 'passed' : unsure ? 'unavailable' : 'failed',
              detail,
            });
          }
        }
      }
      const interactive = matching.filter(({ check }) => browserChecks.has(check.kind));
      if (interactive.length) {
        checkpoint.browser ??= {};
        // Finished browser work is not repeated after a restart
        if (!checkpoint.browser[item.id]) {
          checkpoint.browser[item.id] = await runInteractions(item, interactive);
          await saveCheckpoint(checkpoint);
        }
        interactive.forEach((criterion, index) =>
          add(criterion, item, checkpoint.browser[item.id][index]),
        );
      }
    }

    const checks = new Map();
    for (const [id, list] of answers) {
      if (!list.length) continue;
      const result = ['passed', 'failed', 'unavailable'].find((name) =>
        list.some((answer) => answer.result === name),
      );
      const chosen = list.filter((answer) => answer.result === result);
      checks.set(id, {
        kind: criteria.find((criterion) => criterion.id === id).check.kind,
        result,
        detail: chosen[0].detail,
        evidenceIds: chosen.map((answer) => answer.evidenceId),
      });
    }
    return checks;
  }

  return {
    provider: inference.provider,
    model: inference.model,
    needsModel: (criteria) =>
      withMeasuredRules(criteria).some((criterion) => criterion.method !== 'deterministic'),

    async analyze({
      task,
      criteria: confirmed,
      evidence,
      earlier,
      appealReason,
      checkpoint,
      saveCheckpoint,
      enterStage,
    }) {
      const criteria = withMeasuredRules(confirmed);
      await enterStage('validation');
      const needsAccount = evidence.some((item) => item.type.startsWith('github'));
      const account = needsAccount ? await githubService.account(task.user_id) : null;
      const items = [];
      for (const row of evidence) {
        items.push({ ...row, ...(await inspect(row, { task, account })) });
      }

      await enterStage('authenticity');
      const reuse = await findReuse(
        task.user_id,
        task.id,
        items.map((item) => item.id),
      );
      const signals = [];
      const signal = (code, item, message) =>
        signals.push({ code, evidenceId: item?.id ?? null, message });
      for (const item of items) {
        const text = item.text ?? item.facts.text ?? item.facts.ocr?.text ?? '';
        const more = `${item.facts.patch ?? ''}\n${item.facts.message ?? ''}`;
        item.suspicious = looksLikeInstructions(`${text}\n${more}`);
        if (item.suspicious) {
          signal(
            'instructions_in_evidence',
            item,
            'The evidence contains text addressed to the verification. It was treated as content only.',
          );
        }
        if (reuse.identical.has(item.id)) {
          signal(
            'identical_evidence',
            item,
            'The same content was submitted for another of your tasks. That can be legitimate.',
          );
        }
        if (reuse.similar.has(item.id)) {
          signal(
            'similar_image',
            item,
            'This image looks similar to one from another of your tasks. That can be legitimate.',
          );
        }
        if (item.facts.editedWith) {
          signal(
            'edited_image',
            item,
            'The metadata names image editing software. Editing can be harmless.',
          );
        }
      }
      const checks = await runChecks({
        criteria: criteria.filter((criterion) => criterion.check),
        items,
        task,
        checkpoint,
        saveCheckpoint,
      });

      await enterStage('semantic');
      const readable = items.filter((item) => !item.problem);
      const assessed = criteria.filter(
        (criterion) =>
          criterion.method !== 'deterministic' &&
          readable.some((item) => criterion.evidenceTypes.includes(item.type)),
      );
      if (assessed.length && !checkpoint.review) {
        checkpoint.review = await reviewEvidence({
          inference,
          task,
          criteria: assessed,
          checks,
          evidence: readable,
          appealReason,
        });
        await saveCheckpoint(checkpoint);
      }
      const review = checkpoint.review;
      for (const id of review?.flagged ?? []) {
        const item = items.find((candidate) => candidate.id === id);
        if (item && !item.suspicious) {
          item.suspicious = true;
          signal(
            'instructions_in_evidence',
            item,
            'The evidence appears to contain text addressed to the verification.',
          );
        }
      }
      for (const id of review?.irrelevant ?? []) {
        const item = items.find((candidate) => candidate.id === id);
        if (item) signal('irrelevant_evidence', item, 'This does not seem related to the task.');
      }
      for (const text of review?.contradictions ?? []) signal('contradiction', null, text);

      await enterStage('decision');
      const decision = decide({
        criteria,
        evidence: items.map((item) => ({
          id: item.id,
          type: item.type,
          // A missing repository is a checked fact; an unreadable file is not evidence at all
          usable: !item.problem || item.type.startsWith('github') || item.type === 'website',
          suspicious: item.suspicious,
          reused: reuse.identical.has(item.id) || reuse.similar.has(item.id),
        })),
        checks,
        reviews: new Map(Object.entries(review?.reviews ?? {})),
        earlier,
      });

      const untested = [...checks.values()].filter((check) => check.result === 'unavailable');
      const limitations = [
        ...new Set([...untested.map((check) => check.detail), ...(review?.notes ?? [])]),
      ];
      return {
        ...decision,
        signals,
        reducedMode: untested.length > 0,
        usedModel: assessed.length > 0,
        report: {
          facts: items.map((item) => ({
            evidenceId: item.id,
            type: item.type,
            lines: factLines(item),
          })),
          checks: criteria
            .filter((criterion) => checks.has(criterion.id))
            .map((criterion) => ({
              criterionId: criterion.id,
              kind: criterion.check.kind,
              result: checks.get(criterion.id).result,
              detail: checks.get(criterion.id).detail,
            })),
          limitations,
          notice:
            'Hashes, metadata and analysis cannot prove that a file is authentic. Assessments can be wrong, and you can appeal.',
        },
      };
    },
  };
}
