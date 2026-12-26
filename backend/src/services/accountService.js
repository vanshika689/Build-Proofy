import { z } from 'zod';
import { AppError } from '../utils/errors.js';

// Raising this asks every user for consent again
export const policyVersion = '2026-12';

const timezone = z
  .string()
  .max(64)
  .refine((value) => {
    try {
      new Intl.DateTimeFormat('en', { timeZone: value });
      return true;
    } catch {
      return false;
    }
  }, 'is not a known time zone');

export const profileSchema = z.strictObject({
  displayName: z.string().trim().min(1).max(80).optional(),
  timezone: timezone.optional(),
  onboardingCompleted: z.literal(true).optional(),
  feedbackStyle: z.enum(['supportive', 'direct', 'humorous', 'professional']).optional(),
  themeMode: z.enum(['system', 'light', 'dark']).optional(),
  challengesEnabled: z.boolean().optional(),
  notificationsEnabled: z.boolean().optional(),
  notifyVerification: z.boolean().optional(),
  notifyAppeals: z.boolean().optional(),
  notifyReminders: z.boolean().optional(),
  reminderLeadMinutes: z.number().int().min(0).max(10080).optional(),
  evidenceRetentionDays: z.number().int().min(1).max(3650).optional(),
});

const profileColumns = { displayName: 'display_name', timezone: 'timezone' };
const preferenceColumns = {
  feedbackStyle: 'feedback_style',
  themeMode: 'theme_mode',
  challengesEnabled: 'challenges_enabled',
  notificationsEnabled: 'notifications_enabled',
  notifyVerification: 'notify_verification',
  notifyAppeals: 'notify_appeals',
  notifyReminders: 'notify_reminders',
  reminderLeadMinutes: 'reminder_lead_minutes',
  evidenceRetentionDays: 'evidence_retention_days',
};

export async function hasConsent(client, userId, { lock = false } = {}) {
  const { rows } = await client.query(
    `select analysis_consent_at is not null and analysis_consent_version = $2 as granted
     from profiles where id = $1 ${lock ? 'for share' : ''}`,
    [userId, policyVersion],
  );
  return rows[0]?.granted === true;
}

export async function requireConsent(client, userId) {
  if (!(await hasConsent(client, userId, { lock: true }))) {
    throw new AppError(
      403,
      'consent_needed',
      'Allow evidence analysis in Settings before using this feature.',
    );
  }
}

export function createAccountService({ database, env, usage, accountAdmin, github, features }) {
  async function read(client, userId) {
    const { rows } = await client.query(
      `select p.*, u.feedback_style, u.theme_mode, u.challenges_enabled, u.notifications_enabled,
         u.notify_verification, u.notify_appeals, u.notify_reminders, u.reminder_lead_minutes,
         u.evidence_retention_days, storage_used(p.id) as storage_used,
         (select login from linked_accounts l where l.user_id = p.id and provider = 'github') as github_login,
         (select 'repo' = any(scopes) from linked_accounts l
           where l.user_id = p.id and provider = 'github') as github_private
       from profiles p join user_preferences u on u.user_id = p.id where p.id = $1`,
      [userId],
    );
    const row = rows[0];
    return {
      id: row.id,
      displayName: row.display_name,
      timezone: row.timezone,
      onboardingCompleted: row.onboarding_completed_at !== null,
      consent: {
        granted: row.analysis_consent_at !== null && row.analysis_consent_version === policyVersion,
        grantedAt: row.analysis_consent_at,
        policyVersion,
      },
      preferences: {
        feedbackStyle: row.feedback_style,
        themeMode: row.theme_mode,
        challengesEnabled: row.challenges_enabled,
        notificationsEnabled: row.notifications_enabled,
        notifyVerification: row.notify_verification,
        notifyAppeals: row.notify_appeals,
        notifyReminders: row.notify_reminders,
        reminderLeadMinutes: row.reminder_lead_minutes,
        evidenceRetentionDays: row.evidence_retention_days,
      },
      github: row.github_login
        ? { login: row.github_login, includesPrivate: row.github_private }
        : null,
      usage: {
        storageBytes: Number(row.storage_used),
        storageLimitBytes: env.LIMIT_STORAGE_MB * 1024 * 1024,
        verificationsToday: await usage.usedToday(userId, 'verification', client),
        verificationsPerDay: env.LIMIT_VERIFICATIONS_PER_DAY,
        generationsToday: await usage.usedToday(userId, 'criteria_generation', client),
        generationsPerDay: env.LIMIT_GENERATIONS_PER_DAY,
      },
      features,
    };
  }

  return {
    read: (userId) => read(database, userId),

    async update(userId, changes) {
      return database.transaction(async (client) => {
        const save = async (table, key, columns) => {
          const fields = Object.keys(changes).filter((field) => columns[field]);
          if (!fields.length) return;
          const sets = fields.map((field, index) => `${columns[field]} = $${index + 2}`);
          await client.query(`update ${table} set ${sets.join(', ')} where ${key} = $1`, [
            userId,
            ...fields.map((field) => changes[field]),
          ]);
        };
        await save('profiles', 'id', profileColumns);
        await save('user_preferences', 'user_id', preferenceColumns);
        if (changes.onboardingCompleted) {
          await client.query(
            'update profiles set onboarding_completed_at = coalesce(onboarding_completed_at, now()) where id = $1',
            [userId],
          );
        }
        return read(client, userId);
      });
    },

    async setConsent(userId, { granted, version }) {
      if (granted && version !== policyVersion) {
        throw new AppError(
          409,
          'policy_changed',
          'The privacy policy changed. Please read it again.',
        );
      }
      return database.transaction(async (client) => {
        const { rows } = await client.query(
          'select analysis_consent_at, analysis_consent_version from profiles where id = $1 for update',
          [userId],
        );
        const active =
          rows[0].analysis_consent_at !== null &&
          rows[0].analysis_consent_version === policyVersion;
        if (active !== granted) {
          await client.query(
            'insert into consent_records (user_id, action, policy_version) values ($1, $2, $3)',
            [userId, granted ? 'granted' : 'withdrawn', policyVersion],
          );
          await client.query(
            `update profiles set analysis_consent_at = case when $2 then now() end,
               analysis_consent_version = case when $2 then $3 end where id = $1`,
            [userId, granted, policyVersion],
          );
        }
        return read(client, userId);
      });
    },

    async remove(userId, logger) {
      // Deleting an account must not depend on GitHub being reachable
      await github.unlink(userId).catch((error) => {
        logger.warn({ err: error }, 'GitHub access could not be revoked');
      });
      // The hosted sign-in service deletes with a database role that can't run the
      // app's triggers, so the data goes first, with the owner's rights. Both steps
      // can be repeated if the second fails
      await database.query('delete from public.profiles where id = $1', [userId]);
      await accountAdmin.deleteAccount(userId);
    },
  };
}
