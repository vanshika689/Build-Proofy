# Security

## Protections

| Area | Measure |
|---|---|
| Sign-in | Tokens are checked against the public keys of the sign-in service: signature, issuer, audience, role, expiry. A failed key download is an outage, not a sign-out |
| Sensitive actions | Deleting the account needs a password entered within the last 10 minutes |
| Separation | Every query is limited to the signed-in user. Row-level security and composite keys are a second barrier |
| Completion | Only the server can complete a task. The database refuses it without confirmed criteria and a passing attempt |
| History | Attempts, results, consent and audit records can't be changed |
| Uploads | Type read from the content, 10 MB, two at a time, pixel limit, random storage names, links valid for 5 minutes |
| PDFs | Read in a separate thread that is stopped after 20 seconds or 150 MB |
| Websites | Only public hosts on ports 80 and 443. Every address of a name is checked, and the checked address is used for the connection. Redirects are checked again |
| Test browser | Fixed interactions only. Requests to private networks, WebSockets and downloads are blocked. Writing requests are only allowed to the tested site during a form check |
| Text in evidence | Marked as data with a random boundary, searched for instructions, and never able to change the decision rules |
| GitHub | PKCE, single-use state bound to the signed-in user, token encrypted with AES-256-GCM and tied to the account. No scope unless private repositories are wanted |
| Notifications | Push messages contain no task titles or evidence |
| Limits | Requests per address and per user, daily quotas reserved before work starts |
| Logs | Secrets are removed from every line, query strings are left out, evidence isn't logged |
| App | Session encrypted with the Android keystore, backups off, HTTPS only in release builds, server keys refused |
| Releases | Release builds stop without the release key. The workflow checks key, address and version |

## Audit, December 2026

| Finding | Severity | Status |
|---|---|---|
| A 600 KB PDF could unpack to over 1.3 GB and stop the server | High | Fixed, tested |
| Saved sync answers kept the text of deleted tasks for up to 30 days | Medium | Fixed, tested |
| Automatic checks asked for analysis consent although nothing was sent to the model | Low | Fixed, tested |
| The form check could fill in the wrong text field and report a working page as broken | Low | Fixed, tested |
| An anchor link to text that was already visible counted as proof | Low | Fixed, tested |
| A GitHub answer was lost when Android had stopped the app in the meantime | Low | Fixed, tested on the emulator |

## Known gaps

- `npm audit` reports four moderate entries with one cause: `css-what`, used by `cheerio`. The fault needs attacker-written selectors. This server uses fixed selectors only.
- The test browser checks a host name before each request, but the browser resolves the name again itself. A name that changes its address in between could reach another host from the browser provider's network, not from this server.
- The detection of instructions in evidence is a signal. It can miss wording, which is why the decision rules don't depend on it.
- The app has no certificate pinning. It trusts the certificates of the phone.
- The local database on the phone isn't encrypted by the app. It relies on Android's app separation and device encryption.
- No independent penetration test was made, and the hosted setup hasn't been checked.

## Secrets

| Secret | Place |
|---|---|
| Database address, service key, Cloudflare token, GitHub secret, encryption key, Firebase service account | Render environment, or `backend/.env` on your computer |
| SMTP password | Supabase dashboard |
| Release key and its passwords | GitHub environment `release`, plus a private backup |

None of them belongs in the app, the repository, an issue or a chat. If one leaks, replace it at its provider. Replacing `TOKEN_ENCRYPTION_KEY` disconnects all linked GitHub accounts.
