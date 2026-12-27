# Verification

The rules are in `backend/src/verification/decision.js`. The hosted model only gives an assessment per criterion; it can't complete a task.

## Steps

1. **Submit.** The server checks criteria, evidence and consent, then queues a job. There is no daily limit per user.
2. **Validation.** Files, websites and commits are read. Facts are stored.
3. **Authenticity.** Hashes find evidence that was used for another task. Text addressed to the verification is flagged.
4. **Checks.** Automatic checks run.
5. **Assessment.** The hosted model assesses the remaining criteria, including the content of points with a word count. It is given the task, each point and the results the program measured.
6. **Decision.** The rules below give a verdict per criterion and an outcome for the task.

Progress is saved between steps, so a server restart continues the job. Finished browser and model work isn't repeated.

## Automatic checks

| Check | Evidence | Passes when |
|---|---|---|
| Enough words | Text, document | The word count is reached |
| Website opens, shows a text, has an element | Website | The page contains it |
| Counter, form, link, text field, phone width | Website | The interaction works in a real browser |
| Commit exists | GitHub commit | It is dated after the task was created. Optional: linked author, file path |
| Enough commits | GitHub repository | The number is reached since the task was created |

A word count is a constraint, never proof on its own. A point that states one, such as "Minimum 20 words", "No more than 300 words" or "Between 100 and 200 words", gets the count measured by the program, and the model also judges whether the text is relevant, meaningful content for the task. It passes only when both pass; a failed count always fails, and content clearly judged unrelated or meaningless fails as well. The model is given the task title and description, the point and the measured result. Only a point with "This check decides alone" is decided by the count alone. The report shows the word count, the content assessment and the decision separately.

These are fixed templates. Users can't add scripts or selectors. Browser checks need the user's confirmation that they may test the website, and never fill in password or payment forms.

A criterion can be decided by its check alone, by the model, or by both. When every criterion is decided by a check, nothing is sent to the model and no analysis consent is needed.

## Verdict per criterion

| Situation | Verdict |
|---|---|
| No suitable evidence | Uncertain |
| The check failed | Failed, whatever the model says |
| The check could not run | Uncertain, never replaced by an impression |
| Model: satisfied, confidence at least 0.7, names real evidence | Passed |
| Same, but all of that evidence was used for another task | Needs at least 0.85 |
| All of that evidence contains text addressed to the verification | Uncertain |
| Model: not satisfied, confidence at least 0.6 | Failed. Uncertain if the check passed |
| Anything else | Uncertain |
| Passed earlier, now uncertain, criterion and evidence unchanged | Stays passed |

## Outcome

| Outcome | When |
|---|---|
| Accepted | Every required criterion passed |
| Partially completed | Something passed, but a required criterion is open |
| Rejected | Nothing passed and a required criterion failed |
| More evidence needed | Nothing passed and suitable evidence is missing |
| Uncertain | Nothing could be decided |
| Service failure | A service kept failing or was unavailable for too long. Not a rejection: the evidence is kept and can be verified again |

Progress is the total weight of the passed criteria. A task can be accepted below 100% when only optional criteria are open.

## Waiting

Brief rate limits and outages of the model are tried again up to three times within one request, after about 1 and 2 seconds, or after the wait the service asks for, up to 8 seconds. After that the job waits 30 seconds, then 1, 2, 4 and 8 minutes, then 10 minutes each time, and ends as a service failure after ten waits, with the evidence kept. An answer that names no criterion is asked for once more at once. A used-up daily AI allowance is not retried: the job waits for the reset at 00:00 UTC and continues by itself. No job waits longer than 72 hours. If the test browser is unavailable, the affected criteria stay uncertain and the report says so.

## After a rejection

- **Question:** an optional question about what is missing, in the chosen feedback style. Answering or skipping has no effect on the result.
- **Appeal:** one per decision. The same evidence is assessed again with the user's reason as a claim, not as proof.

## Limits

- Hashes, metadata and analysis can't prove that a file is authentic. The app says so in every report.
- Word counts prove length, not quality.
- Users write their own criteria, so a user can make them trivial. The app supports honesty; it doesn't enforce it against its own user.
- Only four images and about 24,000 characters are assessed per verification. PDFs are read up to 30 pages.
- The quality of real model answers hasn't been measured systematically. On December 27 a few cases were checked by hand with Cloudflare Workers AI: on-topic text passed; unrelated, random and too short text failed.
