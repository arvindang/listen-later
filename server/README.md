# Readio server

A Cloudflare Worker with a D1 database that holds each person's **inbox** for AI assistants: Claude, ChatGPT or any
MCP client leaves requests ("add this article", "follow this feed") at a private MCP address, and the Readio app
claims and applies them. The design and the exact API are in [`docs/MCP.md`](../docs/MCP.md).

- `src/index.ts` routes requests and runs the daily cleanup.
- `src/api.ts` is the app's `/v1` API, `src/mcp.ts` the MCP endpoint (`POST /mcp/<token>`), `src/inbox.ts` the
  database work.
- `migrations/` holds the D1 schema.

## Local development

```sh
npm ci
npx wrangler d1 migrations apply readio --local
npx wrangler dev            # http://localhost:8787
```

## Tests

```sh
npm test                    # vitest inside the Workers runtime, with the migrations applied to a local D1
npx tsc --noEmit
```

## Deploy

1. `npx wrangler login`
2. `npx wrangler d1 create readio`, then put the printed `database_id` in `wrangler.jsonc`.
3. `npx wrangler d1 migrations apply readio --remote`
4. `npx wrangler deploy`. The Worker answers on `https://readio.<account>.workers.dev`.
5. Optional: add a custom domain under the Worker's Settings ▸ Domains & Routes in the Cloudflare dashboard (or a
   `routes` entry in `wrangler.jsonc`), and set `ReadioServerURL` in `project.yml` to it.

The cron trigger in `wrangler.jsonc` runs the cleanup once a day. Later schema changes go in a new numbered file in
`migrations/`, applied with step 3.

## Trying it

Create an inbox and note the `appKey` and `mcpUrl`:

```sh
curl -s -X POST http://localhost:8787/v1/inboxes -d '{}'
```

Add an article through MCP, then claim it as the app would:

```sh
curl -s "$MCP_URL" -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"tools/call",
  "params":{"name":"add_article","arguments":{"url":"https://example.com/post"},
  "_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}'

curl -s -X POST http://localhost:8787/v1/inbox/claim -H "Authorization: Bearer $APP_KEY" -d '{}'
```

Or open the MCP inspector with `npx @modelcontextprotocol/inspector`, choose Streamable HTTP and paste the `mcpUrl`.
