# Build Proof

An Android app where a task is completed with evidence, not a checkbox.

You say what "done" means, submit proof, and a verification engine checks each point. You can appeal every decision.

> **Not released.** The app is complete and tested on a local backend. It isn't deployed, and there is no public download yet. The hosted services haven't been tried with real accounts. See [docs/PLAN.md](docs/PLAN.md).

## What it does

- **Tasks:** priorities, due dates, reminders, repeats, subtasks, categories, tags and search. All of it works offline and syncs later
- **Criteria:** write your own or ask for suggestions. Each point has a weight and can carry an automatic check
- **Evidence:** screenshots, photos, documents, text, websites, GitHub commits and repositories
- **Verification:** automatic checks, text recognition and an assessment by a hosted model. Fixed rules make the decision, not the model
- **Afterwards:** partial progress, optional questions after a rejection, appeals, reports and history
- **Overview:** Today, calendar, insights, notifications, light and dark themes

## Folders

| Folder | Contents |
|---|---|
| `mobile/` | Android app (Flutter, Dart) |
| `backend/` | API server and verification worker (Node.js 22, Express, JavaScript) |
| `supabase/migrations/` | Database schema |
| `docs/` | Documentation |
| `.github/workflows/` | Automated checks and the manual release workflow |
| `render.yaml` | Hosting settings for the server |

## Quick start (PowerShell)

No online accounts are needed. Use two windows, both starting in the repository folder.

```powershell
cd backend
npm.cmd ci
npx.cmd --yes node@22 scripts/dev-local.js
```

```powershell
cd mobile
flutter pub get
flutter emulators --launch Pixel_6
flutter run --dart-define-from-file=config/development.json
```

Create an account in the app. The confirmation code appears in the backend window.

## Documentation

| Document | Contents |
|---|---|
| [PLAN](docs/PLAN.md) | Progress, test results, what is still unproven |
| [SETUP](docs/SETUP.md) | Local development, settings, troubleshooting |
| [TESTING](docs/TESTING.md) | Automated tests and the manual checklist |
| [ARCHITECTURE](docs/ARCHITECTURE.md) | Structure, offline sync, jobs, limits |
| [VERIFICATION](docs/VERIFICATION.md) | How a decision is made |
| [DATABASE](docs/DATABASE.md) | Tables, states, access rules, migrations |
| [API](docs/API.md) | Endpoints, errors, rate limits |
| [SECURITY](docs/SECURITY.md) | Protections, audit results, known gaps |
| [DEPLOYMENT](docs/DEPLOYMENT.md) | Hosting on free plans, step by step |
| [RELEASE](docs/RELEASE.md) | Signing key, APK and GitHub Releases |
| [PROJECT_RULES](docs/PROJECT_RULES.md) | Rules for working on this repository |
