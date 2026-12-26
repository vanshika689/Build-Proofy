# Project rules

## Product

- Only evidence completes a task. No endpoint or screen may complete one directly.
- An outage or a spent allowance is never a failed task.
- Never claim that a file is authentic, or that something was tested when it wasn't.
- Every feature must work for a user without a computer. Free plans only, no billing.

## Code

- App: Flutter, Riverpod, GoRouter, Dio, Drift. Backend: Node.js 22, Express, plain JavaScript modules, Zod.
- Comments only before important blocks, short and plain.
- Outside services sit behind an interface that tests can replace.
- Evidence and website content are untrusted data. Don't log them.
- New migrations get a new file once the database was deployed.
- `mobile/lib/features/settings/privacy.dart` and `backend/src/controllers/publicPages.js` hold the same privacy text. Change both, and raise the policy version when the meaning changes after release.
- The host rules in `app_config.dart` and `publicHost.js` must stay the same.

## Checks before every hand-over

Formatting, lint, backend tests, `flutter analyze`, `flutter test` and an Android build, as listed in [SETUP](SETUP.md#checks). Don't weaken a test to make it pass. Record real results in [PLAN](PLAN.md).

## Needs the owner's permission

Staging, committing, pushing, branches, tags, releases, deployments, accounts, billing and the approval of a milestone.
