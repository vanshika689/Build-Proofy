# Database

PostgreSQL, meant for Supabase. There are 28 tables.

**Status:** tested on PostgreSQL 19 in two forms: an embedded version for most tests, and a real server with several connections for simultaneous requests. Both use small stand-ins for Supabase's `auth` and `storage` schemas. It has **not** run on Supabase.

## Tables

| Area | Tables |
|---|---|
| Account | `profiles`, `user_preferences`, `consent_records`, `linked_accounts`, `device_tokens`, `notifications` |
| Tasks | `tasks`, `categories`, `tags`, `task_tags` |
| Requirements | `criteria_versions`, `acceptance_criteria` |
| Evidence | `evidence`, `evidence_hashes` |
| Verification | `verification_jobs`, `verification_job_evidence`, `verification_attempts`, `criterion_verification_results` |
| Accountability | `challenges`, `challenge_responses`, `appeals` |
| Sync | `user_sync_state`, `sync_tombstones`, `client_operations` |
| Operations | `usage_counters`, `audit_logs`, `file_cleanup`, `oauth_states` |

Subtasks are rows in `tasks` with a `parent_task_id`.

## Task states

| State | Meaning | Can move to |
|---|---|---|
| `pending` | Not started | in_progress, awaiting_evidence, verification_queued, archived |
| `in_progress` | Being worked on | pending, awaiting_evidence, verification_queued, archived |
| `awaiting_evidence` | Evidence is needed | in_progress, verification_queued, archived |
| `verification_queued` | Waiting for verification | verifying, in_progress, awaiting_evidence, archived |
| `verifying` | Being verified | completed, partially_completed, uncertain, rejected, awaiting_evidence, verification_queued |
| `partially_completed` | Some requirements verified | awaiting_evidence, verification_queued, challenge_pending, archived |
| `uncertain` | Could not be decided | in_progress, awaiting_evidence, verification_queued, archived |
| `rejected` | Evidence did not meet the requirements | awaiting_evidence, verification_queued, challenge_pending, archived |
| `challenge_pending` | Reserved and not used at the moment. An open question doesn't change the task state | in_progress, awaiting_evidence, verification_queued, archived |
| `completed` | Verified | archived |
| `archived` | Hidden from lists | only the state it had before |

A database trigger enforces this table. An uncertain task can't move to a challenge, and an interrupted verification returns to `verification_queued`.

**Attempt outcomes:** `accepted`, `partially_completed`, `rejected`, `uncertain`, `additional_evidence_required`, `infrastructure_error`. The last one records a service failure, never a failed task.

## Rules the database enforces

- New tasks start as `pending`. `completed` requires **confirmed** active criteria, a latest attempt that was accepted for them, and a pass on every mandatory criterion.
- Criteria must total 100 and include a mandatory item before confirmation. Afterwards they are frozen and can't be deleted, only replaced by a newer version.
- A task can only use confirmed criteria. The criteria of a completed task, archived or not, can't be swapped or replaced.
- Verification jobs need confirmed criteria and keep them. Attempts use the criteria of their job and are numbered without gaps.
- An attempt and its results are saved in one transaction. Nothing can be added later.
- Attempts, criterion results, audit logs and consent records can't be changed or deleted, and their tables can't be emptied. They disappear only with the task or account they belong to. Audit records without a user are permanent.
- `tasks.verified_progress` is calculated from the latest results: the total weight of the passed criteria. A value sent by the server is ignored. Service failures don't reduce it, and new criteria reset it. A completed task can be below 100 when an optional criterion didn't pass.
- A task can't be placed under its own subtask, directly or indirectly.
- Each task has at most one active job, one draft and one confirmed criteria version.
- Submitted evidence can't be changed, only erased. The row stays so that old reports remain understandable. Evidence can't be erased while it is being verified.
- Files of deleted evidence and unfinished uploads are listed in `file_cleanup` and removed later, even after the account is gone.
- A repeating task creates one follow-up, at the same local time. Missed dates are skipped. A monthly task due on the 31st moves to the last day of a shorter month and stays on that day.
- Related rows always belong to the same user, through composite foreign keys.
- Every change to a task, category or tag gets the next number in its owner's change counter. Deletions leave a tombstone. Both are for offline sync.
- `reserve_usage` and `settle_usage` count quotas without exceeding a limit.

**Consent:** `consent_records` keeps each grant and withdrawal with its policy version. `profiles.analysis_consent_at` holds only the current state.

**Feedback styles:** `supportive` (default), `direct`, `humorous`, `professional`.

**Evidence hashes:** `sha256` for identical files, `phash64` for similar images, `git_commit` for commits. A match is a signal, not proof of dishonesty.

## Access rules

- Row-level security is on for every table. Signed-in users read only their own rows; anonymous visitors read nothing.
- Clients may update only their display name, time zone, onboarding time, preferences and notification read markers. Everything else goes through the API.
- Stored GitHub tokens are hidden even from their owner.
- Tables, sequences and functions added by later migrations are closed to clients until access is granted.
- The `evidence` bucket is private, with a 10 MB file limit and a fixed list of file types. Uploads go through the API.

## Migrations

| File | Contents |
|---|---|
| `..000100_core_tables` | Types, account, tasks, criteria |
| `..000200_verification_tables` | Evidence, jobs, attempts, challenges, appeals |
| `..000250_sync_and_quotas` | Sync, device tokens, quotas |
| `..000300_integrity_rules` | Triggers and state rules |
| `..000400_security_policies` | Access rules and the storage bucket |
| `20261217000100_features` | Reminders, automatic checks, evidence deletion, appeals, notification settings, GitHub linking |

The local environment applies them by itself. For a hosted database, with `backend/.env` filled in:

```powershell
cd backend
npx.cmd --yes node@22 scripts/migrate.js            # lists pending migrations
npx.cmd --yes node@22 scripts/migrate.js --apply    # applies them
```

Each migration is applied completely or not at all, and history is kept in the same table the Supabase tool uses.

These rules protect against mistakes in server code and against clients. The database owner could still remove the rules themselves, so owner credentials must stay private.

**Policy:** these files may be edited only because they have never been applied to a shared database. After the first hosted run, every change needs a new file.
