# Readio for AI assistants (MCP)

Let someone ask Claude, ChatGPT or any MCP client to "add this article to Readio", "follow this blog", and later
"tidy my queue". Readio has no account and keeps the library in each person's private iCloud database, which no
server can read. So the assistant never touches the library. It leaves requests in a small per-person **inbox** on
our server, and the app picks them up and applies them, the same way the share sheet already hands links over through
`Shared/Inbox.swift`.

```
Claude / ChatGPT ──MCP──► Worker ──► inbox (D1) ◄──claim/report── Readio app ──► SwiftData + iCloud
```

## What a person sees

1. **More ▸ Connect an AI Assistant** in the app. One screen explains what it does and what is stored.
2. **Turn On** creates an inbox and shows a private address, like `https://<server>/mcp/rk_3Fh…`, with
   **Copy** and **Share**, and two lines on adding it in Claude (Customize ▸ Connectors ▸ Add custom connector, "No
   sign-in") and ChatGPT.
3. Anyone with the address can add things to their Readio, nothing more. **Get a New Address** replaces it and the old
   one stops working at once. **Turn Off** deletes the inbox and everything in it from the server.
4. Requests show up next time Readio opens or refreshes in the background. The assistant can ask what happened to
   them, so it can say "Added, it's third in your queue" or "That feed couldn't be found".

The address is set up once per iCloud account, not per device: the keys are kept in iCloud Keychain, so the iPad
sees the same connection as the iPhone.

## Hosting

The plan already settles on one Cloudflare Worker with D1 (see `PLAN.md`, Server). This adds routes to it. The
Workers free plan covers 100,000 requests a day and D1's free tier 5 GB, far beyond this. Deploying needs a Cloudflare
account and, ideally, a domain; until then the app reads the server address from `ReadioServerURL` in `project.yml`.

## Keys

| Key | Who holds it | Can |
|---|---|---|
| `appKey` (`ra_` + 32 random bytes, base64url) | The app, in iCloud Keychain | Claim and report requests, rotate, delete |
| `mcpToken` (`rk_` + 32 random bytes, base64url) | The MCP address, so the assistant | Add requests, list and cancel its own requests |

The server stores only SHA-256 hashes of both. A leaked MCP address can't read the library (the server doesn't have
it), can't see the app key, and is fixed by rotating.

## App API (`/v1`)

All JSON. App calls send `Authorization: Bearer <appKey>`. Errors are `{"error": "<code>", "message": "…"}` with a
4xx status. Unknown fields are ignored, so either side can grow.

| Call | Body | Answer |
|---|---|---|
| `POST /v1/inboxes` | `{}` | `201 {"inboxId", "appKey", "mcpToken", "mcpUrl"}` |
| `POST /v1/inbox/claim` | `{"limit"?: 50}` | `{"requests": [Request]}`: pending ones not leased in the last 5 minutes, now leased to this caller for 5 minutes, oldest first |
| `POST /v1/inbox/results` | `{"results": [{"id", "status": "done" \| "failed", "message"?, "title"?}]}` | `{"updated": n}` |
| `POST /v1/inbox/rotate` | `{}` | `{"mcpToken", "mcpUrl"}`; the old token stops working |
| `DELETE /v1/inbox` | none | `204`; inbox, tokens and requests are gone |

A **Request** is:

```json
{
  "id": "req_…",
  "kind": "add_article" | "add_feed",
  "url": "https://…",
  "title": "optional, add_article only",
  "queue": "none" | "next" | "last",      // add_article, default "none"
  "autoQueue": false,                      // add_feed, default false
  "createdAt": "2026-12-16T21:30:00Z"
}
```

The lease means two devices opening at once don't both apply the same request. If one does slip through, it's
harmless: `Library.save` merges articles by link and `FeedManager.follow` refuses a duplicate feed, which the app
reports as done ("Already following").

## MCP endpoint

`POST /mcp/<mcpToken>`, Streamable HTTP, stateless, JSON responses (no SSE). Supports protocol `2026-07-28` (no
handshake, version in `_meta`, `server/discover`) and the older `2025-11-25` and `2025-06-18` (`initialize`,
`notifications/initialized`, `ping`), because clients will straddle both for a while. `GET` returns 405. An unknown
token returns 404, so the address can't be probed for validity beyond that.

### Tools

| Tool | Input | Does |
|---|---|---|
| `add_article` | `url`, `title?`, `queue?: "none" \| "next" \| "last"` | Saves a web article. `next`/`last` also put it in the listening queue |
| `add_feed` | `url` (feed or site address), `auto_queue?: bool` | Follows an RSS/Atom feed. Readio finds the feed from a site address |
| `list_requests` | `status?: "pending" \| "done" \| "failed" \| "all"`, `limit?` (default 20, max 100) | What was sent and what happened, newest first, with Readio's message |
| `cancel_request` | `id` | Withdraws and deletes a request Readio hasn't picked up yet |

Each result has a one-line text answer for the model plus `structuredContent`. The descriptions tell the model that
requests are applied when the app next opens, usually within minutes on an active phone, so it shouldn't promise
"done" until `list_requests` says so. `list_requests` is `readOnlyHint`; the others are not destructive.

## Limits

- URLs must be `http` or `https`, at most 2,048 characters; titles at most 300. Bodies over 64 KB are refused.
- At most 500 pending requests per inbox and 60 new requests a minute per inbox.
- At most 10 new inboxes an hour per IP address.
- Done and failed requests are deleted after 30 days, pending ones after 90. An inbox nobody has claimed from in a year
  is deleted, with its requests (a daily cron).

## In the app

- `App/Sources/Assistant*.swift`: the client, the iCloud Keychain storage, applying requests and the settings screen.
- Applying runs when the app becomes active and in the existing background refresh, which is now scheduled when an
  assistant is connected even with no feeds.
- `add_article` uses `Library.save(_:title:addToQueue:)`, then `playNext` for `queue: "next"`; it reports done once
  the link is saved, with the article's title. Fetching the page carries on as for the share sheet, and a page that
  fails to load still shows in the library with "Open original".
- `add_feed` uses `FeedManager.address` and `follow`, and reports the feed's error message if it fails.

## Later: reading the library

"What's in my queue?" and "tidy my queue" need the assistant to see the library. The app would push a small snapshot
(queue order, titles, lengths, played state, feeds; no article text) to the inbox whenever it changes, and new
commands (`reorder_queue`, `remove_from_queue`, `mark_played`, `unfollow_feed`) would go through the same inbox,
each naming articles by the snapshot's IDs. This copies some library data to our server, so it gets its own switch
and notice, as `PLAN.md` describes for ChatGPT.

## Not doing

- OAuth sign-in. A secret address is what a no-account app can offer, and every major client accepts one.
- Push notifications to wake the app. They'd need an APNs key on the server; the background refresh is enough for now.
