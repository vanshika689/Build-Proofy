import { findTask } from '../db/taskRows.js';
import { AppError, notFoundError } from '../utils/errors.js';
import { countWords } from '../verification/documentText.js';
import { recordAudit } from './auditService.js';
import { toChallenge } from './verificationService.js';

const fewestWords = 5;

// Challenges help with planning. Nothing depends on them, and skipping one has no effect
export function createChallengeService({ database }) {
  async function lockOpen(client, userId, challengeId) {
    const found = await client.query(
      'select task_id from challenges where id = $1 and user_id = $2',
      [challengeId, userId],
    );
    if (!found.rows.length) throw notFoundError('This challenge');
    const task = await findTask(client, userId, found.rows[0].task_id, { lock: true });
    const { rows } = await client.query('select * from challenges where id = $1 for update', [
      challengeId,
    ]);
    if (rows[0].status !== 'open') {
      throw new AppError(409, 'challenge_closed', 'This challenge is already closed.');
    }
    return { challenge: rows[0], task };
  }

  async function continueTask(client, task) {
    if (['rejected', 'partially_completed', 'challenge_pending'].includes(task.status)) {
      await client.query("update tasks set status = 'awaiting_evidence' where id = $1", [task.id]);
    }
  }

  return {
    async respond(userId, challengeId, response) {
      return database.transaction(async (client) => {
        const { challenge, task } = await lockOpen(client, userId, challengeId);
        const accepted = countWords(response) >= fewestWords;
        const note = accepted
          ? 'Thanks. Submit new evidence whenever you are ready.'
          : 'Please write at least one short sentence.';
        await client.query(
          `insert into challenge_responses (challenge_id, user_id, response, accepted, review_note)
           values ($1, $2, $3, $4, $5)`,
          [challengeId, userId, response, accepted, note],
        );
        if (accepted) {
          const { rows } = await client.query(
            "update challenges set status = 'completed', completed_at = now() where id = $1 returning *",
            [challengeId],
          );
          await continueTask(client, task);
          await recordAudit(client, userId, 'task', task.id, 'challenge_completed');
          return { accepted, note, challenge: toChallenge(rows[0]) };
        }
        return { accepted, note, challenge: toChallenge(challenge) };
      });
    },

    async skip(userId, challengeId) {
      await database.transaction(async (client) => {
        const { task } = await lockOpen(client, userId, challengeId);
        await client.query("update challenges set status = 'cancelled' where id = $1", [
          challengeId,
        ]);
        await recordAudit(client, userId, 'task', task.id, 'challenge_skipped');
      });
    },
  };
}
