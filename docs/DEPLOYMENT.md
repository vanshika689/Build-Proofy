# Deployment

**Status:** nothing is deployed. These steps were written from the code and the providers' documentation. They haven't been tried with real accounts, and provider pages can look different.

Everything uses free plans. If a provider asks for payment details, stop and check before going on. Never enter secrets in the repository or a chat.

## 1. Supabase: database, sign-in, files

1. Create a free project. Keep the database password in a password manager.
2. **Connect > Session pooler:** copy the address for `DATABASE_URL`.
3. **Database settings > SSL certificate:** download it for `DATABASE_CA_CERT`. Write line breaks as `\n`:

```powershell
((Get-Content "$HOME\Downloads\prod-ca-2021.crt") -join '\n') | Set-Clipboard
```

4. Copy `backend/.env.example` to `backend/.env` and fill in `DATABASE_URL` and `DATABASE_CA_CERT`. Then apply the migrations:

```powershell
cd backend
npx.cmd --yes node@22 scripts/migrate.js            # lists what is missing
npx.cmd --yes node@22 scripts/migrate.js --apply    # applies it
```

5. **Authentication > JWT signing keys:** use an asymmetric key (ES256). The server refuses the older shared secret.
6. **Authentication > Sign in / Providers > Email:** keep "Confirm email" on, set the minimum password length to 8.
7. **Authentication > Email templates:** the app asks for a code, not a link. Use `{{ .Token }}` in *Confirm signup* and *Reset password*:

```html
<p>Your Build Proof code is <strong>{{ .Token }}</strong></p>
```

8. **Storage:** the private bucket `evidence` was created by the migrations. Check that it isn't public.
9. **Project settings > API keys:** the *publishable* key goes into the app, the *secret* key only onto the server.

### Email (SMTP)

The built-in email service only reaches members of your own team and sends very few messages. Public sign-up needs your own SMTP provider under **Authentication > Emails > SMTP settings**. Choose one with a free plan. Most need a domain you own for reliable delivery. Enter the password only in the Supabase dashboard.

Until this works, people outside your team can't create accounts.

## 2. Render: server

1. Create a free account and connect the repository. This needs a pushed commit.
2. **New > Blueprint** reads `render.yaml`. Automatic deployment is off.
3. Enter the settings:

| Setting | Value |
|---|---|
| `DATABASE_URL`, `DATABASE_CA_CERT` | From step 1 |
| `SUPABASE_URL` | `https://PROJECT_REF.supabase.co` |
| `SUPABASE_SERVICE_KEY` | Supabase secret key |
| `PUBLIC_URL` | `https://YOUR-SERVICE.onrender.com` |
| `SUPPORT_CONTACT` | A public contact for the privacy policy, not a private address |

4. Deploy, then check:

```powershell
Invoke-RestMethod https://YOUR-SERVICE.onrender.com/health/ready
```

5. **Check the proxy setting.** Call any address more than 120 times a minute from one network while a phone on mobile data uses the app. If the phone is limited too, raise `TRUST_PROXY_HOPS`.

## 3. Cloudflare: hosted model and browser

1. Create a free account. Don't add a payment method.
2. Create an API token with **Workers AI: Read** and **Browser Rendering: Edit** only.
3. On Render, set `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_API_TOKEN`, `INFERENCE_PROVIDER=cloudflare` and `BROWSER_PROVIDER=cloudflare`.
4. Verify a task with a screenshot and one with a website. Compare the used allowance in the dashboard with the server's own count in `usage_counters`.

Without these settings the app works with own criteria and automatic checks that need no browser.

### Why Cloudflare for the model (decided December 20, 2026)

The owner chose Cloudflare Workers AI as the only hosted model provider, with `@cf/google/gemma-4-26b-a4b-it` (`INFERENCE_MODEL`). Ollama stays for local development. Groq was compared and kept as a possible later alternative; it is not implemented, and there is no automatic switch between providers.

- **Why:** the free plan needs no payment method and stops at its daily allowance instead of billing. The model reads images, which screenshots and photos need, and Cloudflare states it keeps no prompts and doesn't train on them. The same account also gives the hosted browser for website checks.
- **Allowance:** 10,000 neurons a day on the free plan. The server keeps its own count and stops at `LIMIT_INFERENCE_UNITS_PER_DAY` (8,000 by default), counting about 9,091 neurons per million input tokens, 27,273 per million output tokens and 1,200 tokens per image. These rates match Cloudflare's published rates for this model (checked December 27), and a measured request of 290 input and 306 output tokens was counted as 11 neurons.
- **Capacity:** a text verification used 7 to 9 neurons in local tests, so 8,000 neurons allow several hundred verifications a day across all users, fewer with images. **This is an estimate from a few requests, not a measurement under load.** There is no daily limit per user. Cloudflare allows 10,000 neurons a day per account, reset at 00:00 UTC; the server stops its own use at 8,000 (`LIMIT_INFERENCE_UNITS_PER_DAY`). When that is used up, or Cloudflare reports its allowance as used up, verifications wait with their evidence kept and continue by themselves after the reset. Each server counts only its own use: a local backend using the same Cloudflare account takes from the same 10,000. Brief rate limits and outages are retried: three tries within a request (waits of about 1 and 2 s, or what the service asks for, up to 8 s), then growing waits of the job from 30 s up to 10 min, ending after ten waits with the evidence kept. On a sleeping free Render service, waiting jobs continue once someone opens the app.
- **Limits:** the model isn't on Cloudflare's list of models with JSON mode, so whether `response_format` with a JSON schema is honoured had to be checked; in local tests on December 27 the answers followed the schema. An answer that breaks the schema or names no criterion is asked for once more. If it still can't be used, the job is tried again and finally ends as a service failure ("Could not be checked"), never as approval. The final decision always comes from the fixed rules in `decision.js`. Groq's free plan was smaller for this use (about 100 requests a day per model, and its only image model is a preview).

## 4. GitHub linking (optional)

1. **GitHub > Settings > Developer settings > OAuth apps > New.** The callback address is `https://YOUR-SERVICE.onrender.com/github/callback`.
2. Create an encryption key:

```powershell
$bytes = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes); [Convert]::ToBase64String($bytes) | Set-Clipboard
```

3. On Render, set `GITHUB_CLIENT_ID`, `GITHUB_CLIENT_SECRET` and `TOKEN_ENCRYPTION_KEY`.

## 5. Firebase: push messages (optional)

1. Create a project without Analytics and add the Android app `com.buildproof.app`. `google-services.json` isn't needed in the project.
2. **Project settings > Service accounts:** create a key. Enter the whole file on one line as `FIREBASE_SERVICE_ACCOUNT` on Render, then delete the file.
3. The four public values for the app are in the downloaded `google-services.json`:

| App setting | Field |
|---|---|
| `FIREBASE_API_KEY` | `current_key` |
| `FIREBASE_APP_ID` | `mobilesdk_app_id` |
| `FIREBASE_SENDER_ID` | `project_number` |
| `FIREBASE_PROJECT_ID` | `project_id` |

Without Firebase, results are shown in the app, and reminders still work on the phone.

## 6. The app

Follow [RELEASE](RELEASE.md), then the [hosted checks](TESTING.md#hosted-services).

## Operation

| Situation | What to do |
|---|---|
| Update the server | Run the tests, apply new migrations, then **Manual Deploy** on Render |
| Supabase project paused | Restore it in the dashboard. The app shows "Service unavailable" until then |
| Model allowance used up | Nothing. Jobs continue after midnight UTC |
| Storage nearly full | Delete old evidence or lower `LIMIT_STORAGE_MB` |
| Backup | Free Supabase projects have no automatic backups you can rely on. Export the database regularly with `pg_dump` |
