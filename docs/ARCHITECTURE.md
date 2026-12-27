# Architecture

```mermaid
flowchart LR
  App[Android app] -->|sign-in| Auth[Supabase Auth]
  App -->|HTTPS| API[API and worker on Render]
  API --> DB[(Supabase PostgreSQL)]
  API --> Files[Private file storage]
  API --> Model[Hosted model, Workers AI]
  API --> Browser[Browser Run]
  API --> GitHub[GitHub API]
  API --> Push[Firebase Cloud Messaging]
```

The published app only talks to public HTTPS services. It never depends on a developer's computer. The API and the verification worker share one process, because the free hosting plan has no background workers.

## Backend (`backend/src`)

| Folder | Contents |
|---|---|
| `config` | Settings, logging, removal of secrets from logs |
| `routes`, `controllers`, `validators`, `middleware` | HTTP layer, input checks, sign-in, rate limits, uploads |
| `services` | Tasks, sync, criteria, evidence, verification, account, analytics |
| `inference` | Hosted model behind one interface (Workers AI, or Ollama for development) |
| `integrations` | Storage, GitHub, browser, push, account administration |
| `verification` | Checks, file reading, safe website access, decision rules |
| `workers` | Verification queue and maintenance |

`backend/dev/localPlatform.js` stands in for the sign-in and file services during development. It isn't used by the hosted server.

## App (`mobile/lib`)

| Folder | Contents |
|---|---|
| `app` | Router, tab layout, themes |
| `core` | Settings, design system, network, session, local database, sync, notifications |
| `features` | One folder per feature |

Riverpod holds state, GoRouter navigates, Dio sends requests, Drift stores data on the phone.

## Offline and sync

- Each account has its own database on the phone with the last server copy of its tasks and a queue of own changes.
- Every change gets a unique id, so a repeated request has one effect.
- An edit carries the old and the new value. Edits to different fields are merged. Edits to the same field are shown to the user, who decides.
- The server numbers every change per account. The phone asks for everything after its last number.
- Evidence added offline is kept as a draft and uploaded later. Verification, criteria changes and appeals need a connection.
- Opened reports, history and insights are saved for offline reading.
- When a request gets no answer at all, the app asks Android whether any network exists. Only then does it say "offline"; otherwise the server may be waking up.

## Verification queue

Jobs are rows in PostgreSQL. A worker takes a job for two minutes and renews that lease while it works. If the server stops, another run takes over after the lease ends. The old run can't save its result. Jobs that keep failing are given up as a service failure.

## Connection states

Free hosting sleeps when idle and takes about a minute to wake. The app calls `GET /health/ready` and shows Connecting, Waking the server, No answer, Offline, Service unavailable, Too many checks, Update needed or Ready. It reconnects by itself. A ready or hidden app sends no checks, so it never keeps the server awake on purpose.

## Public addresses only

A release build refuses to start unless its server address uses HTTPS and is a named public host. Local names, IP addresses and known tunnel services are refused. The server applies the same rules to its own settings in production.

## Limits

Verifications and criteria suggestions have no limit per user (removed December 27). The shared model allowance below is the only daily limit on them.

| Limit | Default |
|---|---|
| Evidence per user | 50 MB |
| Evidence of all users | 800 MB |
| Model units of all users and day | 8,000 of 10,000 free |
| Browser seconds of all users and day | 480 of 600 free |

Days follow UTC. The shared limits stay below the free allowances as known in December 2026.

## Limits of free hosting

- This is a public beta on free infrastructure, not an always-on service.
- Render sleeps after about 15 idle minutes. Waiting jobs, retention and missed deadline messages continue when someone next uses the app. No artificial traffic is used to prevent this.
- Supabase pauses a free project after about a week of low activity. The owner must restore it by hand.
- Free plans have 512 MB of memory, so uploads, text recognition and browser checks run one or two at a time.
