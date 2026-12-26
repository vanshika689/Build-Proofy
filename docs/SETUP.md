# Setup on Windows

Commands are for PowerShell. Every block starts in the repository folder. This page is for development only; users install the published app.

## Requirements

- Flutter 3.50 or newer, with Android Studio and the Android SDK
- Node.js with `npm`
- An emulator, or an Android 7.0+ phone

The backend runs on **Node.js 22**, the version used for hosting. You don't have to replace another installed version: `npx.cmd --yes node@22` downloads Node 22 into the npm cache and uses it for one command. On the development computer, Node 24.15.0 sometimes ended with a native crash, so use 22 for the backend and its tests. Node 22 gets security updates until April 2027.

If `adb` isn't recognised, run this once in each new window:

```powershell
$env:Path += ";$env:LOCALAPPDATA\Android\Sdk\platform-tools"
```

## Install dependencies

```powershell
cd backend
npm.cmd ci
cd ..\mobile
flutter pub get
```

`npm` may warn that the engine is unsupported when another Node version is installed. That is expected.

## Backend

Run it in its own window:

```powershell
cd backend
npx.cmd --yes node@22 scripts/dev-local.js
```

It is ready when it prints `local environment ready`. It starts the API on port 8080, stand-ins for the sign-in and file services on port 54321, and an embedded PostgreSQL.

| Topic | What to know |
|---|---|
| Confirmation and reset codes | Printed in this window instead of sent by email |
| Data | Kept in `backend/.local`. Add `--reset` to start empty |
| Stop | `Ctrl+C`, or close the window. Ending the process in Task Manager or with `Stop-Process` skips the clean shutdown |
| Only one copy | A second start is refused while one runs, so two copies never write the same database |
| Simulate a database outage | Add `--no-db` |
| Real Cloudflare, GitHub or Firebase services | Put their settings into `backend/.env.local`, which Git ignores |
| Website interactions with your own Chrome | `BROWSER_PROVIDER=local` in `backend/.env.local` |
| Free local model | `INFERENCE_PROVIDER=ollama` and a suitable `INFERENCE_MODEL`, with Ollama installed |

Without a model, criteria suggestions and model assessments answer "not available on this server yet". Own criteria with automatic checks work.

Find a program that blocks a port:

```powershell
Get-NetTCPConnection -LocalPort 8080,54321 -State Listen | ForEach-Object { Get-Process -Id $_.OwningProcess }
```

## App on the emulator

```powershell
cd mobile
flutter emulators --launch Pixel_6
flutter run --dart-define-from-file=config/development.json
```

Wait for the home screen before `flutter run`. With several devices, add `-d emulator-5554`. Press `r` for hot reload, `R` for hot restart and `q` to quit. Changes to `config/*.json` or Android files need a new `flutter run`.

## App on a phone over USB

Turn on USB debugging on the phone, connect it and accept the prompt. Then:

```powershell
cd mobile
adb devices
adb reverse tcp:8080 tcp:8080
adb reverse tcp:54321 tcp:54321
flutter run --dart-define-from-file=config/device.json
```

Repeat both `adb reverse` commands after reconnecting the cable. With an emulator also running, add `-s DEVICE_ID` to `adb` and `-d DEVICE_ID` to `flutter run`.

## Build and install a debug APK

```powershell
cd mobile
flutter build apk --debug --dart-define-from-file=config/development.json
adb install -r build\app\outputs\flutter-apk\app-debug.apk
Get-FileHash build\app\outputs\flutter-apk\app-debug.apk -Algorithm SHA256
```

Use `config/device.json` for a USB phone. This APK is **debug-signed**, only works with a local backend and must not be shared. For a signed APK see [RELEASE](RELEASE.md).

## Checks

```powershell
cd backend
npx.cmd --yes node@22 node_modules/prettier/bin/prettier.cjs --check .
npx.cmd --yes node@22 node_modules/eslint/bin/eslint.js .
npx.cmd --yes node@22 node_modules/vitest/vitest.mjs run
```

```powershell
cd mobile
dart format --output=none --set-exit-if-changed .
flutter analyze
flutter test
```

Close the emulator before the backend tests. Together they can overload the computer, and test databases then start too slowly.

## Server settings

`dev-local.js` needs no file. `npm start` and the migration command read `backend/.env`, a copy of `backend/.env.example`. Git ignores it.

| Variable | Default | Purpose |
|---|---|---|
| `NODE_ENV` | `development` | `production` when hosted |
| `HOST`, `PORT` | `0.0.0.0`, `8080` | Where the server listens |
| `LOG_LEVEL` | `info` | Detail of the log |
| `DATABASE_URL` | required | PostgreSQL address. Options after `?` are ignored |
| `DATABASE_SSL`, `DATABASE_CA_CERT` | `verify` | Encryption. `disable` is refused in production |
| `DATABASE_POOL_MAX` | `5` | Maximum connections |
| `RATE_LIMIT_PER_MINUTE` | `120` | Requests per address and per account |
| `TRUST_PROXY_HOPS` | `0` | Proxies in front of the server; at least 1 in production |
| `MINIMUM_APP_BUILD` | `1` | Oldest supported app build |
| `PUBLIC_URL` | empty | Public address, needed for GitHub linking |
| `SUPABASE_URL`, `SUPABASE_SERVICE_KEY` | required in production | Sign-in, files, account deletion |
| `INFERENCE_PROVIDER`, `INFERENCE_MODEL`, `INFERENCE_TIMEOUT_SECONDS` | `none` | Hosted model |
| `INFERENCE_INPUT_UNITS_PER_MILLION`, `INFERENCE_OUTPUT_UNITS_PER_MILLION` | price of the default model | Counting the shared allowance. Change them with the model |
| `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_API_TOKEN` | empty | Model and test browser |
| `OLLAMA_URL` | `http://127.0.0.1:11434` | Local model, development only |
| `BROWSER_PROVIDER` | `none` | `cloudflare`, or `local` in development |
| `GITHUB_CLIENT_ID`, `GITHUB_CLIENT_SECRET`, `TOKEN_ENCRYPTION_KEY` | empty | GitHub linking |
| `FIREBASE_SERVICE_ACCOUNT` | empty | Push messages |
| `RELEASE_REPOSITORY` | empty | `owner/name`, for update notices |
| `SUPPORT_CONTACT` | empty | Shown in the privacy policy |
| `WORKER_ENABLED`, `OCR_ENABLED`, `OCR_TIMEOUT_SECONDS` | `true`, `true`, `60` | Verification worker and text recognition |
| `IMAGE_SIMILARITY_DISTANCE` | `6` | How similar images must be to count as reused |
| `LIMIT_*` | see [ARCHITECTURE](ARCHITECTURE.md#daily-limits) | Quotas |

Blank values count as missing. Wrong settings stop the server with the name of the setting, never its value.

## App settings

Files in `mobile/config/` are built into the app and can be read by anyone, so they must never contain secrets: `API_BASE_URL`, `AUTH_BASE_URL`, `AUTH_PUBLIC_KEY`, and optionally `FIREBASE_API_KEY`, `FIREBASE_APP_ID`, `FIREBASE_SENDER_ID`, `FIREBASE_PROJECT_ID`.

## Troubleshooting

| Problem | Fix |
|---|---|
| `npm` or `npx` is blocked by the execution policy | Use `npm.cmd` and `npx.cmd`, as above |
| App stays on "Waking the server" | Start the backend. On a phone, repeat both `adb reverse` commands |
| Sign-in fails but the server is ready | Port 54321 isn't reachable, see above |
| "This build cannot run" | Add `--dart-define-from-file=...` |
| `INSTALL_FAILED_UPDATE_INCOMPATIBLE` | `adb uninstall com.buildproof.app`, then install again. This removes the app's local data |
| Release build stops with "Release signing is not set up" | Intended, see [RELEASE](RELEASE.md) |
| "The local backend is already running" or "Port … is already in use" | Stop the other copy with `Ctrl+C` in its window |
| "The local database could not be opened" | Don't use `--reset`. Copy `backend/.local` to a safe place first, then see below |

### A local database that won't open

The embedded database can be damaged when two copies write to it, which the start script now prevents. Before December 18, 2026 a second start could open it while the first was still running.

1. Stop every copy and copy `backend/.local` somewhere outside the repository.
2. Find the error behind the message by opening a copy of the folder with `new PGlite(folder, { debug: 1 })`.
3. "could not locate a valid checkpoint record" means the control file points to a log position that was overwritten. Pointing it to the last valid checkpoint in `pg_wal` lets PostgreSQL replay the rest. Try this on a copy first and check the data before changing the real folder.
4. `--reset` deletes every local account, task and file. Use it only when nothing in the folder is needed.
