import { findTask } from '../db/taskRows.js';
import { criteriaSystem, asData } from '../inference/prompts.js';
import { AppError, nextUtcDay, notFoundError, ServiceUnavailable } from '../utils/errors.js';
import { balanceWeights, generatedSchema } from '../validators/criteria.js';
import { recordAudit } from './auditService.js';
import { hasConsent, requireConsent } from './accountService.js';
import { metrics } from './usageService.js';

const editable = new Set([
  'pending',
  'in_progress',
  'awaiting_evidence',
  'partially_completed',
  'uncertain',
  'rejected',
  'challenge_pending',
]);

const comparable = (item) => [
  item.description.trim(),
  item.weight,
  item.mandatory,
  item.evidenceTypes,
  item.evidenceHint ?? '',
  item.method ?? 'hybrid',
  item.check ?? null,
];

export const toCriterion = (row) => ({
  id: row.id,
  position: row.position,
  description: row.description,
  weight: row.weight,
  mandatory: row.is_mandatory,
  evidenceTypes: row.evidence_types,
  evidenceHint: row.evidence_hint,
  method: row.verification_method,
  check: row.check_spec,
});

export async function readVersions(client, userId, taskId, statuses) {
  const { rows } = await client.query(
    `select v.*, coalesce((
       select jsonb_agg(to_jsonb(c) order by c.position)
       from acceptance_criteria c where c.criteria_version_id = v.id), '[]') as criteria
     from criteria_versions v
     where v.task_id = $1 and v.user_id = $2 and v.status = any($3)
     order by v.version_number desc`,
    [taskId, userId, statuses],
  );
  return rows.map((row) => ({
    id: row.id,
    number: row.version_number,
    status: row.status,
    source: row.source,
    criteria: row.criteria.map(toCriterion),
    suggestedSubtasks: row.suggested_subtasks,
    clarifyingQuestions: row.clarifying_questions,
    suggestedRewrite: row.suggested_rewrite,
    confirmedAt: row.confirmed_at,
  }));
}

export function createCriteriaService({ database, env, usage, inference }) {
  async function editableTask(client, userId, taskId, options) {
    const task = await findTask(client, userId, taskId, options);
    if (!task) throw notFoundError('This task');
    if (!editable.has(task.status)) {
      throw new AppError(
        409,
        'criteria_locked',
        'Criteria cannot change while the task is being verified, completed or archived.',
      );
    }
    return task;
  }

  async function saveDraft(client, userId, taskId, source, criteria, extra = {}) {
    await client.query("delete from criteria_versions where task_id = $1 and status = 'draft'", [
      taskId,
    ]);
    const { rows } = await client.query(
      `insert into criteria_versions (task_id, user_id, version_number, source, suggested_subtasks,
         clarifying_questions, suggested_rewrite)
       values ($1, $2, (select coalesce(max(version_number), 0) + 1 from criteria_versions where task_id = $1),
         $3, $4, $5, $6) returning id`,
      [
        taskId,
        userId,
        source,
        JSON.stringify(extra.suggestedSubtasks ?? []),
        JSON.stringify(extra.clarifyingQuestions ?? []),
        extra.suggestedRewrite ?? null,
      ],
    );
    for (const [index, item] of criteria.entries()) {
      await client.query(
        `insert into acceptance_criteria (criteria_version_id, user_id, position, description, weight,
           is_mandatory, evidence_types, evidence_hint, verification_method, check_spec)
         values ($1, $2, $3, $4, $5, $6, $7::text[]::evidence_type[], $8, $9, $10)`,
        [
          rows[0].id,
          userId,
          index + 1,
          item.description,
          item.weight,
          item.mandatory,
          item.evidenceTypes,
          item.evidenceHint ?? '',
          item.method ?? 'hybrid',
          item.check ? JSON.stringify(item.check) : null,
        ],
      );
    }
    return (await readVersions(client, userId, taskId, ['draft']))[0];
  }

  // Makes a draft the task's criteria. A task with criteria asks for proof
  async function confirmVersion(client, userId, taskId, draft) {
    await client.query(
      "update criteria_versions set status = 'superseded' where task_id = $1 and status = 'confirmed'",
      [taskId],
    );
    await client.query(
      "update criteria_versions set status = 'confirmed', confirmed_at = now() where id = $1",
      [draft.id],
    );
    await client.query(
      'update tasks set active_criteria_version_id = $2, requires_proof = true where id = $1',
      [taskId, draft.id],
    );
    await recordAudit(client, userId, 'task', taskId, 'criteria_confirmed', {
      version: draft.number,
    });
    return (await readVersions(client, userId, taskId, ['confirmed']))[0];
  }

  const sameCriteria = (a, b) =>
    JSON.stringify(a.map(comparable)) === JSON.stringify(b.map(comparable));

  return {
    async generate(userId, taskId) {
      const task = await editableTask(database, userId, taskId);
      await requireConsent(database, userId);
      if (!inference.available) {
        throw new ServiceUnavailable('provider_unavailable', 'no model is configured');
      }
      const limit = env.LIMIT_GENERATIONS_PER_DAY;
      const period = await usage.reserve(userId, metrics.generation, 1, limit);
      if (!period) {
        throw new AppError(
          429,
          'daily_limit',
          `You can generate criteria ${limit} times a day. You can still write them yourself.`,
          { retryAt: nextUtcDay().toISOString() },
        );
      }
      let proposal;
      try {
        proposal = await inference.generate(
          {
            purpose: 'criteria',
            system: criteriaSystem,
            text: asData(
              'task',
              JSON.stringify({ title: task.title, description: task.description }),
            ),
            maxTokens: 2000,
          },
          generatedSchema,
        );
      } catch (error) {
        await usage.settle(userId, metrics.generation, period, 1, 0);
        if (error.name === 'InvalidModelOutput') {
          throw new ServiceUnavailable('provider_unavailable', error.message);
        }
        throw error;
      }
      const weights = balanceWeights(proposal.criteria.map((item) => item.weight));
      const criteria = proposal.criteria.map((item, index) => ({
        ...item,
        description: item.description.trim(),
        weight: weights[index],
        mandatory: item.mandatory || !proposal.criteria.some((other) => other.mandatory),
        evidenceTypes: [...new Set(item.evidenceTypes)],
        method: 'hybrid',
      }));
      return database.transaction(async (client) => {
        await editableTask(client, userId, taskId, { lock: true });
        if (!(await hasConsent(client, userId))) await requireConsent(client, userId);
        await recordAudit(client, userId, 'task', taskId, 'criteria_generated');
        return saveDraft(client, userId, taskId, 'generated', criteria, proposal);
      });
    },

    // A draft never changes the confirmed criteria
    async saveDraft(userId, taskId, { criteria }) {
      return database.transaction(async (client) => {
        await editableTask(client, userId, taskId, { lock: true });
        const [previous] = await readVersions(client, userId, taskId, ['draft', 'confirmed']);
        return saveDraft(
          client,
          userId,
          taskId,
          previous ? 'edited' : 'manual',
          criteria,
          previous?.status === 'draft' ? previous : {},
        );
      });
    },

    async discardDraft(userId, taskId) {
      await database.query(
        "delete from criteria_versions where task_id = $1 and user_id = $2 and status = 'draft'",
        [taskId, userId],
      );
    },

    async confirm(userId, taskId, versionId) {
      return database.transaction(async (client) => {
        await editableTask(client, userId, taskId, { lock: true });
        const [draft] = await readVersions(client, userId, taskId, ['draft']);
        const [active] = await readVersions(client, userId, taskId, ['confirmed']);
        if (active?.id === versionId) return active;
        if (draft?.id !== versionId) {
          throw new AppError(
            409,
            'draft_changed',
            'These criteria changed in the meantime. Please review them again.',
          );
        }
        return confirmVersion(client, userId, taskId, draft);
      });
    },

    // Saving is confirming: one step, and an unchanged list makes no new version
    async save(userId, taskId, input) {
      const { criteria } = input;
      return database.transaction(async (client) => {
        const task = await editableTask(client, userId, taskId, { lock: true });
        const [active] = await readVersions(client, userId, taskId, ['confirmed']);
        if (active && sameCriteria(active.criteria, criteria)) {
          await client.query(
            "delete from criteria_versions where task_id = $1 and status = 'draft'",
            [taskId],
          );
          if (!task.requires_proof) {
            await client.query('update tasks set requires_proof = true where id = $1', [taskId]);
          }
          return active;
        }
        const [previous] = await readVersions(client, userId, taskId, ['draft', 'confirmed']);
        const draft = await saveDraft(
          client,
          userId,
          taskId,
          previous ? 'edited' : 'manual',
          criteria,
          previous?.status === 'draft' ? previous : {},
        );
        return confirmVersion(client, userId, taskId, draft);
      });
    },

    async copyToNextTask(client, userId, taskId, criteria) {
      const draft = await saveDraft(client, userId, taskId, 'edited', criteria);
      return confirmVersion(client, userId, taskId, draft);
    },
  };
}
