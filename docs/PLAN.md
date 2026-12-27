# Plan and progress

Goal: a public Android app that anyone can install and use over the internet, at no cost, without depending on a developer's computer.

Last updated: 2026-12-25, after the simpler completion and new design (S1 to S3) were built and tested locally.

## Progress

| Milestone | Implementation | Automated tests | Local integration | Hosted services | Manual review | Owner approval | Commit, push | Deployment |
|---|---|---|---|---|---|---|---|---|
| M1 Foundation | Complete | Passed | Passed | Not tested | All 14 local tests passed on a phone, December 18 | **Approved**, December 18 | Partly, see below | None |
| M2 Accounts, tasks, sync | Complete | Passed | Passed | Started | All 25 local tests passed on a phone, December 19; hosted H2.1 to H2.11 and H2.14 confirmed December 20; all hosted sign-in, task, sync, conflict and isolation tests (H2.1 to H2.14) confirmed December 20; Render and mobile data open | **Approved locally**, December 19. Final approval after the hosted tests | Partly, see below | None |
| M3 Criteria, evidence | Complete | Passed | Passed; suggestions only with a scripted model | Not tested | 3.1 to 3.7 and 3.9 passed on a phone, December 20 (3.3 and the evidence confirmed through the backend); evidence count check, three fixes and 3.8 open | Waiting | Not made | None |
| M4 Verification | Complete | Passed | Passed for automatic checks; assessments only with a scripted model | Not tested | Open | Waiting | Not made | None |
| M5 Websites | Complete | Passed, with local Chrome | Not tried from the app | Not tested | Open | Waiting | Not made | None |
| M6 Accountability, notifications | Complete | Passed | Question and reminder scheduling passed; appeal only with a scripted model | Not tested | Open | Waiting | Not made | None |
| M7 Overview, polish | Complete | Passed | Passed | Not tested | Open | Waiting | Not made | None |
| M8 Security, release | Complete as far as possible without accounts | Passed | Release build tried with a throwaway key | Workflow never run | Open | Waiting | Not made | None |
| S1 to S3 Simpler tasks, new design | Complete | Passed | Migration applied to the local database only | Migration not applied | Phone checklist open, see TESTING | Waiting | Not made | None |

Only the owner approves a milestone. Passing tests never count as approval.

## Workflow

Each milestone goes through these steps, and the next one starts only after the owner approves:

1. Manual testing by the owner
2. Finding the cause of each bug
3. Fixing it
4. A regression test for it
5. Automated checks
6. Manual retest
7. Milestone audit
8. Commit plan, committed only with the owner's approval

Commits never recreate earlier versions of files or leave a broken state. Code that several milestones share stays uncommitted until all its milestones are approved.

## Commits

| Commit | Content |
|---|---|
| `4c4c65c` | The Flutter project moved into `mobile/`, without content changes |
| `6516c7c` | Line-ending and ignore rules |
| `eb24c2e` | App ignore rules for release keys and Android build output |
| `cb1097e` | Backend tooling, settings validation, logging and secret redaction (58 tests) |
| `4c1df93` | Database schema, integrity rules, access policies and migration runner (149 tests with the previous commit) |
| `11fb531` | Local sign-in and file service stand-in, single-instance guard (163 tests with the previous commits) |
| `99a56c4` | App build settings validation, design tokens, fonts and retry policy (36 tests) |
| `7e39ab3` | JSON and Markdown files kept with LF line endings on checkout |
| `5170d7c` | API client with offline detection, and session handling (60 tests with the previous commits) |
| `fc8af33` | Local task store, change queue and sync (77 tests with the previous commits); includes the M3 evidence draft storage and M4 verification statuses as shared foundations |

Each of these was checked from Git's own snapshot of the staged files: lint, formatting and tests passed, and the files matched the snapshot reviewed before approval. They include shared foundations of later milestones (settings, packages, database tables); the owner accepted these on December 18 without approving those milestones.

`fc8af33` was committed on December 19 after M2 tests 2.19 to 2.24 passed. The owner accepted the M3 evidence draft storage and the M4 verification statuses in it as shared foundations, without approving M3 or M4.

For `5170d7c` the app test helpers were split: `appWith`, which starts the whole app, moved from `test/helpers.dart` to `test/app_helpers.dart`, so the core tests run without the screens. No app code changed.

The rest of the M1 code isn't committed yet. The server entry, the app's router and `main.dart`, `pubspec.yaml`, `env.js` and the Android files serve all milestones at once, so they can only be committed together with M2 to M8.

## M1 manual review, December 18, 2026

Physical phone: OnePlus CPH2467, Android 15, over USB with `adb reverse`. All 14 local tests passed; the details are in [TESTING](TESTING.md#m1-connection).

| Test | Result |
|---|---|
| 1–5 Server checks | Passed |
| 6 Service status | Passed |
| 7–9 Server stopped, recovery, database outage | Passed, and passed again after the fix for test 10 |
| 10 Airplane mode without USB | Failed: "Waking the server" instead of "You are offline". Fixed, then passed |
| 11–13 Themes, large text, landscape | Passed |
| 14 Release build without a key | Refused with "Release signing is not set up", as intended |

**Bug in test 10.** The app treated a failure as offline only for a failed name lookup or a missing network route. The debug build talks to `127.0.0.1`, which needs neither, so without the cable the connection was refused exactly like a stopped server. Hosted addresses weren't affected, because their name lookup fails when the phone is offline.

**Fix.** After a connection fails without any answer, the app asks Android whether a network exists (`connectivity_plus`). A working connection is never questioned, and an answer from the server is never called offline. Regression tests: five in `api_client_test.dart` and `server_status_test.dart`. A sixth group checks that a release build refuses the project's own config files.

**Still pending for M1:** the hosted checks listed in [TESTING](TESTING.md#m1-connection). Approved by the owner on December 18, 2026, for local use.

## Hosted setup

**Sign-in and email, December 19 to 20.** Signing keys are ES256 only. Email sign-in with confirmation is on, minimum password length 8, phone and anonymous sign-in off. Codes are 6 digits; the code emails use `{{ .Token }}` and go out through Brevo SMTP. The backend's `.env` holds the project address and secret key; the app's hosted test settings live outside the repository. The secret key was checked from PowerShell, which sends a browser-like User-Agent by default, and Supabase refuses secret keys from browsers; the check now sends a plain one. The debug APK built with the hosted settings contains the project address and publishable key, and no secret key or database address. First hosted results: see TESTING, M2 hosted results. M2 stays approved locally only until the remaining hosted tests pass.

**Supabase database, December 19.** A free project in eu-west-1 (Ireland). The local backend connects through the session pooler with TLS 1.3 and the Supabase CA certificate; without the certificate the connection is refused. All six migrations were applied with `scripts/migrate.js --apply` and are recorded in `supabase_migrations.schema_migrations`; a second dry run reports none pending. The hosted schema was compared with a fresh copy built from the same migrations: 28 tables, 250 columns, 180 constraints (NOT NULL compared through the columns), 42 triggers including the profile trigger on `auth.users`, 30 row access policies, 25 functions and the client grants all match; every table has row security on. The `evidence` bucket is private with a 10 MB file limit. The M3 to M8 tables are included as shared structure, not as approval of those milestones. Next: sign-in settings, SMTP and the code emails, then the local backend against the hosted project.

## M2 manual review

**Local approval, December 19.** The owner approved M2 locally after the final local audit: all 25 manual tests passed, backend 366 of 366 and app 182 of 182 tests, no secrets in the tree, no open M2 bug. Final approval of M2 follows only after the hosted tests (real emails, sign-in limits, staying signed in, sync over mobile data with the computer off, and 2.1 to 2.25 against the hosted services). The server stays uncommitted until M3 to M8 are reviewed, so Render waits; Supabase and SMTP are set up first and tested with the local backend.

| Test | Result |
|---|---|
| 2.1 Registration, code, setup | Passed |
| 2.2 Wrong code, wrong password | Passed |
| 2.4 Forgot password | Failed first: "The server refused this request" when saving the new password. Fixed, then passed |
| 2.5 Profile | Failed first: "Use the time zone of this phone" showed no response, and a zone could not be chosen. Both fixed, then passed: name, password change, chosen zone, phone zone, kept after reopening |
| 2.6 Sign out and in | Passed |
| 2.7 Staying signed in | Passed |
| 2.8 Title required | Passed |
| 2.9 Task with every field | Passed |
| 2.10 Repeat needs a due date | Passed |
| 2.11 Edit and discard | Passed |
| 2.12 Categories and tags | Passed |
| 2.13 Subtasks | Passed after an improvement: lists showed subtasks as unrelated cards. Now collapsible under their parent |
| 2.14 Start working | Passed |
| 2.15 Archive and restore | Passed |
| 2.16 Delete with subtasks | Passed |
| 2.17 Search, sort and filter | Passed, after the sheet fix below |
| 2.3 Registration errors | Passed |
| 2.18 Calendar | Passed |
| 2.19 Working offline | Passed |
| 2.20 Sending later | Passed: on the server 5 tasks, no repeated titles or ids, nothing deleted; the phone showed all changes saved |
| 2.21 Kept through a restart | Passed. After reconnecting, "No answer" showed for a while before Ready (see the observations) |
| 2.22 Second device | Passed |
| 2.23 Different fields | Passed: both edits kept without a question |
| 2.24 Same field | Passed: conflict with both versions, Keep mine, nothing left; on the server the kept title exists once and the laptop title not at all |
| 2.25 Second account | Passed: 0 tasks, none of the first account's visible, direct open refused (404), change rejected; first account complete after signing in again |

All of these are verified locally (phone, local backend over USB), not on the hosted services.

**Bug in test 2.4.** Only the local stand-in for the sign-in service was wrong. It checked tokens with its private key, but tokens can only be checked with the public key, so every check failed and was answered with `401 bad_jwt`. That broke three things locally: setting a password (reset and Profile), ending the session on sign-out, and signed links to stored files. The app and the backend API were correct, and the hosted Supabase service doesn't use this code. No test covered the local service before.

**Fix.** `backend/dev/localPlatform.js` checks tokens with the public key. Regression tests: 9 in `backend/tests/integration/localPlatform.test.js` (reset, wrong code, expired code, single use, short password, change in Profile, forged tokens refused, sign-out, signed links), 5 of which fail without the fix, and 2 app tests for the requests of a reset.

**Bug in test 2.5.** The button worked: each tap saved the phone's zone (`PATCH /v1/me` answered 200) and Android reported a valid `Asia/Kolkata`. But that was already the saved zone, so nothing on screen changed, and a phone that doesn't report its zone made the button do nothing at all. The checklist was also wrong: Profile has no picker, so the zone can only change by changing the phone's own zone. **Fix:** the button now always says what happened: changed to the new zone, already in use, zone not readable, or the server's error. Four app tests cover a change that is kept after reopening, the same zone, a phone without a zone and a refused save.

**Missing time zone selector in test 2.5.** The Profile row for the time zone had no action, so a zone could only follow the phone. It now opens a searchable list of 313 IANA zones from the `timezone` package already in the app, with today's UTC offset. Search matches city, region or offset. A chosen zone is saved with `PATCH /v1/me` and kept; the current zone, a closed list and a refused save change nothing. The server accepts all 313 names. Four more app tests cover search, saving and keeping a zone, choosing the current zone or closing the list, and a refused save.

**Subtask lists in test 2.13.** On Today, Tasks and Calendar a subtask was drawn as its own card, with nothing linking it to its main task, because the cards never used the stored parent link. Now a parent card shows "x/y subtasks verified" and, when its subtasks are in the same list, a chevron. Subtasks start collapsed; the chevron or the count opens them indented below the parent without opening it, and each parent opens on its own, kept through syncs and tab changes while the app runs. Overdue subtasks, subtasks due today, and every match while searching or filtering stay visible under a collapsed parent. A subtask shown apart from its parent (another Today section, a filter that leaves the parent out, the Calendar) has a "Part of" link to it. Which tasks are listed, their order and the due counts are unchanged. Eleven app tests cover this; six fail without collapsing.

**Filter sheet partly covered, found with test 2.13.** The Sort and filter sheet opened inside the tab, so the floating "New task" button was drawn over its bottom row and could cover a category or tag. It now opens above the whole app.

**Observations from tests 2.19 to 2.21, to investigate.** Criteria and evidence, including criteria written by hand, need a connection (M3). After going online in 2.21 the app showed "No answer" for a while although the backend was healthy, then recovered once the USB forwarding had been checked. The forwarding is lost when the cable is unplugged; whether the app also waited longer than needed after it returned is still to be checked.

**Local database incident, December 18.** After the 2.4 fix the backend wouldn't start: "PGlite failed to initialize properly". Two copies of the start script had written to the same database folder at once: a second start opened it while the first was still running, and only then failed on the busy ports. The control file pointed to a checkpoint that the first copy had overwritten afterwards. A backup was made, the control file was pointed to the last valid checkpoint, and recovery replayed the log to its end; all 6 accounts and 4 tasks are there. The start script now checks the ports before touching any file, takes a lock on `backend/.local` (also before `--reset`), shuts down cleanly when its window is closed, and explains a database that won't open. Five tests cover the lock and the port check; the second start was also tried against the running backend and refused.

## Simpler tasks and new design (S1 to S3)

Approved December 25: Direction D design, the simplified product and the consolidated plan. Built and tested locally; nothing committed.

- Two ways to finish. Everyday tasks are ticked off as done; tasks that require proof finish only through verification. Done is never counted as proven, in Today, Tasks, Insights or the server's figures.
- Creating a task needs only a title. Due date (with No date), steps and Require proof (off) are shown; notes, reminder, repeat, priority, category and tags sit under More options, folded.
- Proof can be switched on later from the task menu. Switching it on reopens a done task; switching it off keeps saved criteria. It can't change while a verification is queued or running.
- New steps go one level deep. Older deeper steps still show, open and finish.
- Criteria are plain sentences with equal weights. Saving also confirms them, in one request (`PUT /tasks/:id/criteria`). Weight, accepted evidence, checks and Required sit under Advanced per point. Every evidence kind stays accepted unless a point narrows it, so valid evidence is never refused by a guess.
- The verify sheet starts with all evidence chosen and shows the criteria count. Verifications and criteria suggestions have no daily limit (December 27).
- Repeating tasks carry proof and confirmed criteria to the next one, once, also after done, reopen and done again.
- Challenges are off for new and existing accounts and can be switched on in settings.
- Design: Newsreader (with its licence), Archivo and IBM Plex Mono; warm paper and ink colours, green for proof, rust for late; flat rows with rules. Light and dark.

Migration `20261226000100_simple_completion.sql` is applied to the local database (backup kept outside the repository) and **not** to the hosted database. Applying it there needs the owner's approval. Older app builds read a done task as open.

Checks on December 25: backend lint and formatting clean, 390 of 390 tests (the browser checks file failed once in its setup while the whole suite ran and passed 17 of 17 alone); app formatting and analysis clean, 202 of 202 tests, including every screen at 2x text and offline.

Phone review on December 25 found 11 layout and usability issues; the owner approved fixing all of them, and they were fixed the same day:

1. Section-title links sat mid-row; they now keep to the right edge and wrap at large text.
2. Selected filter chips were blank in dark mode; their label now turns to paper on ink.
3. The keyboard hid the create button, and a menu brought the keyboard back. The button now sits in a bar above the keyboard, and taps outside a text field or scrolling close it, in the task, step, criteria and evidence fields.
4. The done message stayed until dismissed; it now closes after 4 seconds and the row's Undo clears it.
5. "Finish without proof" is now "Stop requiring proof".
6. Steps in their parent's own list no longer say "Part of" the parent.
7. The off switch and the chosen Appearance option were faint; both are clearer in light and dark.
8. Each criterion and its Advanced toggle share one line; the point's two actions sit left and right.
9. An empty Insights chart is replaced by one line; the category line says "progress toward proof".
10. Upcoming and overdue dates in rows use the same typeface.
11. Verify and Add evidence sit side by side at normal phone text sizes and stack only when space is short.

Checks after the fixes: backend 390 of 390, lint and formatting clean; app formatting and analysis clean, 220 of 220 tests, 18 of them new for these fixes. Debug APK built for the local backend.


December 26: F.1 to F.8 of the final local session passed on the phone. F.4 found that the done message was skipped when the ticked task moved to another section; the message is now set up before saving, with a test that fails without the fix. After it: app formatting and analysis clean, 221 of 221 tests; debug APK rebuilt and installed with the app's data kept. F.9 to F.13 then passed, so the final local session is complete. The accent was changed to deep navy, with green kept only for verified results; 221 of 221 tests after it.

## Results

Backend on Node 22, December 17 and 18, 2026; rerun after the M1 review. Windows 11, emulator Pixel 6 with Android 17.

| Check | Result |
|---|---|
| Backend formatting and lint | Clean |
| Backend tests | 366 of 366 passed (after the M2 test 2.4 fix and the start script guard) |
| App formatting and analysis | Clean |
| App tests | 182 of 182 passed (after the subtask list improvement) |
| Debug APK | Builds, installs and runs |
| Release APK without a key | Refused, as intended |
| Release APK with a throwaway key | Builds, installs and starts. It was built before the last small app fixes |
| `npm audit` | 4 moderate, one cause, see [SECURITY](SECURITY.md#known-gaps) |

Load test on the development computer with an embedded database and one connection, 20 users at once, 600 requests each. No request failed. These numbers don't predict the hosted speed.

| Request | Typical | 95% under |
|---|---|---|
| Profile | 331 ms | 452 ms |
| Changes | 492 ms | 657 ms |
| Task overview | 544 ms | 670 ms |
| Insights | 1,462 ms | 2,223 ms |

### Checked on the emulator

Registration with a code, sign-in, setup, staying signed in after a restart, tasks, reminder scheduling, offline changes and later sending, criteria with an automatic check, text and image evidence, a verified and a rejected task, the question after a rejection, reports, reconnecting on an open report, the return from GitHub, themes and the app icon.

### Fixed during the last checks

The audit findings are in [SECURITY](SECURITY.md#audit-december-2026). In addition:

- Pages that failed offline now load by themselves after reconnecting.
- The back gesture on the GitHub page no longer closes the app.
- Email codes of 6 to 10 digits are accepted, because the sign-in service allows that range.
- Test files run four at a time. Sixteen databases starting together had caused a timeout.

## Not proven

| Item | Needs |
|---|---|
| Supabase, Render, SMTP, use with the computer off | Accounts and a deployment |
| Quality and cost of real model answers | Cloudflare account; provider chosen December 20, see [DEPLOYMENT](DEPLOYMENT.md#why-cloudflare-for-the-model-decided-december-20-2026) |
| Hosted test browser | Cloudflare account |
| GitHub linking with real GitHub | OAuth app |
| Push messages on a phone | Firebase project |
| GitHub Actions | First push |
| Signed public APK, update over an older version | Release key |
| Camera, document picker, TalkBack and delivery of a reminder on time | Manual test, best on a real phone |
| `TRUST_PROXY_HOPS` on Render | Deployment |

## Known issues

- **For M3, criteria and evidence offline (seen in M2 tests 2.19 to 2.21), reviewed December 20:** mostly intended. A task's criteria and evidence come from the server and are kept on the phone once loaded, so a task opened online before shows them offline with a notice that they may be out of date. A task created offline has nothing on the server yet; its page says "This task is not on the server yet. It follows with the next sync." and loads them after the sync. Evidence added offline is queued and uploaded later (3.5 passed). Unconfirmed criteria are kept on the phone (3.2), but confirming criteria and asking for suggestions need a connection, by design: criteria are versioned on the server. Checked on the phone in test 3.9 (passed, December 20): a task opened before shows its criteria and evidence offline, and confirming criteria asks for a connection without changing the confirmed ones. Recorded as intended behaviour, not a bug.
- **For M3, picker copies in the cache (fixed December 20, waiting for the phone retest):** Android's image and file pickers hand the app a copy of each picked file in its cache folder, and the app kept them after making its own copy. Now the picker's copy is removed as soon as the app has its own, and also when a file is too large or can't be saved; a half-written own copy is removed too. Opening the evidence page clears copies left from earlier (for example when the app was closed mid-pick), and signing out removes them with the account's evidence. Only picker copies inside the app's cache are deleted, never the originals in the gallery or in other apps. Evidence waiting to upload is kept in the app's own folder, not in the cache, and stays until it is sent or removed. Tested in `test/core/picker_cache_test.dart` and `test/core/evidence_queue_test.dart`.
- **For M3, wording (fixed December 20, waiting for the phone retest):** in the **Enough words** check, the field "Fewest words" now reads "Minimum word count". The stored check is unchanged (`{"kind":"text_length","words":N}`), so saved criteria keep working; a test opens a saved 50-word check under the new label.
- **For M3 and M8, Supabase secret key (fixed December 20; storage confirmed on the hosted project December 25):** `src/integrations/fileStorage.js` and `src/integrations/accountAdmin.js` sent the secret key both as `apikey` and as `Authorization: Bearer`. New `sb_secret_` keys aren't JWTs, so the Bearer form was refused ("Invalid Compact JWS"). Both now use `src/integrations/serviceKey.js`: a new secret key goes in `apikey` only, and a legacy `service_role` key (a JWT) is still sent both ways. Header tests are in `tests/unit/serviceKey.test.js`. On December 25, with a throwaway account through the local backend against hosted Supabase: upload, signed link, byte-identical download, no access without the signature or with the publishable key alone, deletion, and no new link after deletion all passed.
- **For M8, account deletion on the hosted project (found and fixed December 25):** deleting an account answered 500. Supabase deletes the sign-in account with its own database role, `supabase_auth_admin`, which has no rights on the app's tables, so the app's delete triggers (tombstones, file cleanup queue, history rules) failed during the cascade. Deleting as the app's own role works (checked in a rolled-back transaction). `accountService.remove` now deletes the profile and all its data first, with the owner's rights, then asks the sign-in service to delete the empty account; both steps can be repeated. The test's sign-in stand-in now refuses to delete an account that still has data, like the hosted one, and the two deletion tests fail without the fix. The fixed sequence was run on the hosted project for the throwaway account: its data and sign-in account are gone. Deleting a user with data from the Supabase dashboard still fails for the same reason; delete accounts through the app.
- **For M5:** `npm audit` reports 4 moderate findings in the chain `cheerio` → `cheerio-select` → `css-select` → `css-what` (below 8.1.0): GHSA-4x64-245j-54h4 (selectors re-emitted with raw delimiters), GHSA-2xp8-p559-r942 and GHSA-9j36-46c5-8qff (deeply nested selectors exhaust the call stack). All three need selector text from an attacker; the website checks only use fixed selectors written in the code, so none is reachable today. npm's suggested fix is a downgrade to `cheerio` 0.22 and must not be applied. Recheck, and update when a fixed `cheerio` is available, during the M5 review. No high or critical findings.
- Slow recovery to Ready after the USB cable was plugged back in (M2 test 2.21). It comes from the local `adb reverse` setup; recheck on the hosted server.
- Fixed in `7e39ab3`: on Windows with `core.autocrlf=true`, JSON and Markdown files were checked out with CRLF and `prettier --check` failed for them.

## Known limitations

- Free hosting sleeps and has daily allowances, see [ARCHITECTURE](ARCHITECTURE.md#limits-of-free-hosting).
- Android may deliver reminders up to an hour late. Exact alarms would need an extra permission.
- Subtasks aren't copied to the next task of a repeating one, and its criteria must be confirmed again.
- A completed task can't be reopened, only archived.
- The state `challenge_pending` exists in the database but isn't used.
- Free Supabase projects have no dependable automatic backups.
- Node 24.15.0 crashed natively on the development computer. Node 22 is the project standard.
- Only Android is supported. The iOS folder is an untouched template.

## Blockers

There is no known blocking bug. What remains needs the owner: accounts, credentials, permission to commit, push and deploy, and the release key. The order is in [DEPLOYMENT](DEPLOYMENT.md) and [RELEASE](RELEASE.md).
