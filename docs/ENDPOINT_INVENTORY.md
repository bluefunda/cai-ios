# BFF API Endpoint Inventory

Base URL: `https://api.bluefunda.com/ai`  
Auth: `Authorization: Bearer {access_token}` on every request except `/health`.

---

## Health

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| GET | `/health` | No | Gateway health check |

---

## User

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| GET | `/userinfo` | Yes | Keycloak userinfo (sub, email, name, roles) |
| GET | `/settings` | Yes | User preferences |

---

## Models

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| GET | `/models` | Yes | Available LLM models list |

Response: array of `{ id, name, provider?, description? }` or wrapped object.

---

## Chats

| Method | Path | Body | Description |
|--------|------|------|-------------|
| GET | `/chats` | — | All conversations for current user |
| GET | `/chats/{chatId}/messages` | — | Full message history |
| GET | `/chats/{chatId}/context` | — | Context (role+content only) for AI |
| POST | `/chats/{chatId}` | `{"type":"Human","model":"groq","prompt":"...","mcp_server_name":"...","mcp_server_url":"..."}` | Stream response (SSE) |
| POST | `/chats/{chatId}/persist` | `{"role":"user","content":"..."}` | Persist a message server-side |
| POST | `/chats/{chatId}/title` | `{"message":"..."}` | Auto-generate conversation title |
| POST | `/chats/{chatId}/stop` | `{}` | Abort in-progress stream |

### SSE Event Types (POST /chats/{chatId})

```jsonc
// stream_start
{ "type": "stream_start", "chat_id": "...", "session_id": "..." }

// stream_chunk
{ "type": "stream_chunk", "content": "Hello", "chunk_id": 1, "total_content_length": 5 }

// stream_end
{ "type": "stream_end", "total_chunks": 42, "full_content": "Hello world", "stopped": false }

// stream_heartbeat
{ "type": "stream_heartbeat", "session_id": "...", "chunks": 10, "content_length": 100 }

// stream_error
{ "type": "stream_error", "message": "...", "details": "..." }
```

---

## MCP Servers

| Method | Path | Body | Description |
|--------|------|------|-------------|
| GET | `/mcp` | — | All available MCP servers |
| GET | `/mcp/user` | — | Servers subscribed by current user |
| POST | `/mcp/select` | `{"server_id":"..."}` | Subscribe to a server |
| PUT | `/mcp/config` | `{"config":{}}` | Update server config |

---

## Rate Limits

| Method | Path | Body | Description |
|--------|------|------|-------------|
| GET | `/rate-limit` | — | Current usage + limits |
| PUT | `/rate-limit` | `{"limit":100}` | Update limit (admin) |
| POST | `/rate-limit/block` | `{"blocked":false}` | Block/unblock user (admin) |

### Rate Limit Response Shape

```json
{
  "plan_name": "free",
  "daily_tokens_used": 1234,
  "daily_tokens_limit": 10000,
  "monthly_tokens_used": 5000,
  "monthly_tokens_limit": 100000,
  "hourly_tokens_used": 50,
  "hourly_tokens_limit": 500,
  "is_blocked": false,
  "block_reason": ""
}
```

The chat warns at 75% and 90% of the session (`stats.hourly_tokens_used / hourly_tokens_limit`,
reset in `stats.hourly_reset_seconds`) or weekly window (reset in `reset_in_seconds`). A refused
send arrives on the chat stream as `rate_limited`, or as `error` with `period`
(`hourly`, `weekly`, `org_hourly`, `org_weekly`, `rpm`), `upgrade_required` and `reset_in_seconds`.

---

## Stripe / Subscription

| Method | Path | Description |
|--------|------|-------------|
| GET | `/stripe/subscription` | Current subscription info |
| GET | `/stripe/plans` | Available plans |
| GET | `/subscription` | `{plan, source, is_pro, org_name?, stripe?, apple?}`: `source: "org"` with `org_name` when an organization provides the plan |

## Organization admin (Plan and members)

| Method | Path | Body | Description |
|--------|------|------|-------------|
| GET | `/org/plan` | — | `{org_id, name, plan, seats, admin_email, members, status, start_date, expiry_date, swaps_left}`; 403 for anyone who may not manage the organization |
| POST | `/org/members` | `{"email":"..."}` | Adds a member; answers the plan (409 when all seats are used, 429 at the swap limit) |
| DELETE | `/org/members/{email}` | — | Removes a member (never the admin); answers the plan |

Billing (`/org/portal`, `/org/checkout`) is web only and not called by the app.

---

## Storage (MinIO)

| Method | Path | Query | Description |
|--------|------|-------|-------------|
| GET | `/storage/list` | `bucket`, `prefix` | List objects |
| POST | `/storage/upload` | `bucket` | Upload file (multipart) |
| GET | `/storage/download` | `bucket`, `key` | Download file |
| DELETE | `/storage/delete` | `bucket`, `key` | Delete object |
| POST | `/storage/folder` | — | Create folder (`{"bucket":"...","folder":"..."}`) |
| GET | `/storage/presigned-url` | `bucket`, `key`, `action` | Get presigned S3 URL |
| GET | `/storage/stats` | `bucket` | Bucket usage stats |

---

## Greetings

| Method | Path | Description |
|--------|------|-------------|
| GET | `/greetings` | Welcome messages for home screen |

---

## BlueRequests (`https://api.bluefunda.com/requests`)

Same bearer token. `/rest/trm/v1/...` goes to trm-backend-go; other paths go through trm-bff.
Only the endpoints added for web parity are listed here; the rest are documented in the
services under `CAI/Requests/Services`.

### Releases

| Method | Path | Body / Query | Description |
|--------|------|--------------|-------------|
| GET | `/rest/trm/v1/change-request` | `status=completed&merged=true&limit&offset` | Ready to release: completed requests whose pull requests are all merged (paged) |
| GET | `/rest/trm/v1/release` | — | Every release, with `merged`, `projectId`, `projectName` and `deployment {state, attempt, reason, scheduledFor, items[{repoFullName, tag, state, error}], updatedAt}` |
| POST | `/rest/trm/v1/release` | `{changeRequestId, description, plannedOn (RFC3339 UTC), createdBy, deploy?: {items: [{repoFullName, tag}], allowDowngrade}}` | Release now or schedule |
| PUT | `/rest/trm/v1/release` | `{changeRequestId, description, plannedOn, updatedBy, deploy?}` | Reschedule |
| GET | `/rest/trm/v1/release/versions` | `changeRequestId` | `{repos: [{repoFullName, releases: [{tag, latest, includesCR, firstWithCR}], firstWithCR, error?}]}` |
| POST | `/rest/trm/v1/release/retry` | `changeRequestId` (query) | A failed deploy again, with its versions |
| POST | `/rest/trm/v1/release/mark-released` | `{changeRequestIds, note}` | Released without deploying → `{marked, skipped: [{id, reason}]}` (≤ 200 ids per call) |
| POST | `/rest/trm/v1/release/hide` | `{changeRequestIds}` | Out of Releases → `{hidden, skipped}` |
| POST | `/rest/trm/v1/release/unhide` | `{changeRequestIds}` | Back to Ready → `{unhidden, skipped}` |

### Profile preferences

| Method | Path | Body / Query | Description |
|--------|------|--------------|-------------|
| GET | `/rest/trm/v1/user` | `id` | The profile, with `preferences.viewMode` ("list" or "board") |
| PUT | `/rest/trm/v1/update-user` | `userId` (query), `{updatedBy, preferences: {viewMode}}` | Saves the List / Board choice; the backend merges preferences |

### AI risk assessment

| Method | Path | Body | Description |
|--------|------|------|-------------|
| GET | `/change-requests/{id}/ai-assessment` | — | `{enabled, latest, history}`; the panel is hidden unless `enabled` |
| POST | `/change-requests/{id}/ai-assessment/reanalyse` | `{}` | 202; 409 `agent_not_running` |
| POST | `/change-requests/{id}/ai-assessment/questions` | `{question}` | 202 (≤ 2000 characters, 422 otherwise); the answer arrives as a new `question` turn |

### Teams notification channels (admin)

| Method | Path | Body | Description |
|--------|------|------|-------------|
| GET | `/notifications/channels` | — | Channels `[{id, name, events, enabled, webhookUrlHint}]`; 403 hides the card |
| GET | `/notifications/event-types` | — | `[{type, description, available}]` (the app falls back to the six known events) |
| POST | `/notifications/channels` | `{name, kind: "teams", webhookUrl, events, enabled}` | Adds a channel; the webhook URL is write-only |
| PATCH | `/notifications/channels/{id}` | any of `{name, webhookUrl, events, enabled}` | Edits or turns a channel on/off (the web uses PATCH) |
| DELETE | `/notifications/channels/{id}` | — | Deletes a channel |
| POST | `/notifications/channels/{id}/test` | — | Posts a test card (202) |

### Messages

| Method | Path | Body | Description |
|--------|------|------|-------------|
| POST | `/discussions` | `{userIDs, creatorId, topic, changeRequestId?, kind: "direct" \| "cr" \| "group"}` | New chat; `direct` answers the pair's existing chat |
| POST | `/discussions/{id}/clear` | `{userId}` | Clear chat history (for this user only) |
| POST | `/discussions/{id}/delete` | `{userId}` | Delete chat from this user's list (comes back on a new message) |
| GET | `/discussions/{id}/stream` | — | Server-sent events while a chat is open; the app polls when it isn't available |

Conversations carry `kind` and `changeRequestInfo {id, requestId, shortDescription}`.

---

## Notes

- All endpoints require `Authorization: Bearer {token}` except `/health`.
- Gateway extracts JWT claims and forwards `X-User-ID`, `x-role`, `X-Realm` headers to the BFF automatically — the iOS client only needs to send the `Authorization` header.
- Streaming endpoint (`POST /chats/{chatId}`) has 24-hour server timeout; iOS client uses 120 s.
- Error responses delegate to the BFF backend; shape varies but typically `{"error":"...","message":"..."}`.
- Pagination: not implemented at gateway level; backends may add it in the future.
