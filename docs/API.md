# API

Local address: `http://localhost:8080`. There is no public address yet.

All `/v1` endpoints except `/v1/app/release` need `Authorization: Bearer <access token>` from the sign-in service. Bodies are JSON, dates are ISO 8601 in UTC, and unknown fields are refused.

## Public

| Endpoint | Purpose |
|---|---|
| `GET /health` | The process runs. No database, no rate limit |
| `GET /health/ready` | `200` when the database answers, otherwise `503`. Includes `version` and `minimumAppBuild` |
| `GET /privacy` | Privacy policy as a web page |
| `GET /github/callback` | Returns from GitHub to the app |
| `GET /v1/app/release` | Latest published app version, or `null` |

## Account

| Endpoint | Purpose |
|---|---|
| `GET /v1/me` | Profile, settings, consent, usage and the features this server offers |
| `PATCH /v1/me` | Change the name, time zone or settings |
| `POST /v1/me/consent` | `{ granted, version }` |
| `POST /v1/me/delete` | `{ "confirm": "DELETE" }`, needs a password entered within 10 minutes |
| `POST /v1/github/start`, `POST /v1/github/finish`, `DELETE /v1/github` | Link and unlink GitHub |

## Tasks and sync

| Endpoint | Purpose |
|---|---|
| `POST /v1/operations` | Up to 50 changes in order, see below |
| `GET /v1/changes?since=&limit=` | Everything changed after a number, with deletions |
| `GET /v1/tasks/:id/overview` | Criteria, evidence, job, attempts and challenge of a task |
| `GET /v1/tasks/:id/audit` | History of a task |

```json
{
  "operations": [
    {
      "operationId": "uuid, new for each change",
      "type": "task.update",
      "entityId": "uuid of the task",
      "changes": { "title": { "from": "Old", "to": "New" } }
    }
  ]
}
```

Types: `task.create`, `task.update`, `task.status`, `task.delete`, `category.create`, `category.update`, `category.delete`, `tag.create`, `tag.delete`. Each answer is `applied`, `conflict` (with the fields and the server copy) or `rejected` (with a reason). Repeating an operation returns the first answer. A task can't be completed this way.

## Criteria, evidence and verification

| Endpoint | Purpose |
|---|---|
| `POST /v1/tasks/:id/criteria/generate` | Suggest criteria. Needs consent |
| `PUT`, `DELETE /v1/tasks/:id/criteria/draft` | Save or discard a draft. Weights total 100 |
| `POST /v1/tasks/:id/criteria/confirm` | `{ versionId }` |
| `POST /v1/tasks/:id/evidence` | Text, website, commit or repository |
| `POST /v1/tasks/:id/evidence/file` | `multipart/form-data` with `id`, `type` and `file`, up to 10 MB |
| `GET /v1/evidence/:id/link` | Address of a file, valid for 5 minutes |
| `DELETE /v1/evidence/:id` | Erase the content |
| `POST /v1/tasks/:id/verifications` | `{ key, evidenceIds }`. Repeating a key starts nothing new |
| `GET /v1/verifications/:id`, `POST .../cancel` | Follow or cancel a job |
| `GET /v1/attempts?before=`, `GET /v1/attempts/:id` | History and reports |
| `POST /v1/attempts/:id/appeal` | `{ key, reason }`, once per decision |
| `POST /v1/challenges/:id/respond`, `.../skip` | Answer or skip a question |

## Other

| Endpoint | Purpose |
|---|---|
| `GET /v1/notifications?before=`, `POST /v1/notifications/read` | Notifications in the app |
| `POST /v1/devices`, `POST /v1/devices/remove` | Phones for push messages |
| `GET /v1/analytics` | Figures counted from stored rows |

## Errors

```json
{
  "error": {
    "code": "not_found",
    "message": "This resource does not exist.",
    "requestId": "78b1167d-13e8-4683-be0f-9708bbb63969"
  }
}
```

| Status | Typical codes |
|---|---|
| 400 | `invalid_json`, `invalid_request`, `invalid_address`, `link_failed` |
| 401 | `session_missing`, `session_invalid`, `account_missing` |
| 403 | `consent_needed`, `sign_in_again` |
| 404 | `not_found` |
| 409 | `criteria_needed`, `evidence_missing`, `already_verifying`, `task_closed`, `policy_changed` |
| 413, 415 | `body_too_large`, `file_too_large`, `storage_full`, `unsupported_file` |
| 429 | `rate_limited`, `daily_limit` |
| 503 | `quota_reached`, `provider_unavailable`, `not_configured`, `auth_unavailable`, `server_busy` |
| 500 | `internal_error`; details are only in the server log |

`message` can be shown to users. `details.retryAt` says when trying again makes sense. Every response has an `x-request-id`.

## Rate limits

120 requests a minute per address and per account (`RATE_LIMIT_PER_MINUTE`), and a sixth of that for endpoints that cost more, such as uploads and verifications. Counts are kept in memory and reset when the server restarts.
