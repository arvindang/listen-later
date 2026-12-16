import { createExecutionContext, createScheduledController, waitOnExecutionContext } from "cloudflare:test";
import { env, exports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker from "../src/index";

const BASE = "https://readio.test";
const MODERN = "2026-07-28";
let ip = 0;

interface Inbox {
  inboxId: string;
  appKey: string;
  mcpToken: string;
  mcpUrl: string;
}

const call = (path: string, init?: RequestInit) => exports.default.fetch(new Request(BASE + path, init));

async function newInbox(from = `10.0.0.${++ip}`): Promise<Inbox> {
  const res = await call("/v1/inboxes", { method: "POST", headers: { "CF-Connecting-IP": from }, body: "{}" });
  expect(res.status).toBe(201);
  return res.json();
}

function app(box: Inbox, path: string, body?: unknown, method = "POST") {
  return call(path, {
    method,
    headers: { Authorization: `Bearer ${box.appKey}`, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

/** Posts one JSON-RPC message. Older versions send no _meta, only the header; "none" sends neither, as initialize does. */
async function rpc(url: string, method: string, params: Record<string, any> = {}, version = MODERN) {
  const headers: Record<string, string> = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };
  const p = { ...params };
  if (version === MODERN) {
    p._meta = {
      "io.modelcontextprotocol/protocolVersion": MODERN,
      "io.modelcontextprotocol/clientInfo": { name: "test", version: "1" },
      "io.modelcontextprotocol/clientCapabilities": {},
    };
    headers["MCP-Protocol-Version"] = MODERN;
    headers["Mcp-Method"] = method;
    if (params.name) headers["Mcp-Name"] = params.name;
  } else if (version !== "none") {
    headers["MCP-Protocol-Version"] = version;
  }
  const res = await exports.default.fetch(
    new Request(url, { method: "POST", headers, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params: p }) }),
  );
  return { status: res.status, body: (await res.json()) as any };
}

const tool = async (box: Inbox, name: string, args: Record<string, unknown> = {}) =>
  (await rpc(box.mcpUrl, "tools/call", { name, arguments: args })).body.result;

describe("app API", () => {
  it("creates an inbox with keys and an address on this origin", async () => {
    const box = await newInbox();
    expect(box.appKey).toMatch(/^ra_[A-Za-z0-9_-]{43}$/);
    expect(box.mcpToken).toMatch(/^rk_[A-Za-z0-9_-]{43}$/);
    expect(box.mcpUrl).toBe(`${BASE}/mcp/${box.mcpToken}`);
    const row = await env.DB.prepare("SELECT * FROM inboxes WHERE id = ?").bind(box.inboxId).first<any>();
    expect(row.app_key_hash).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(row)).not.toContain(box.appKey);
    expect(JSON.stringify(row)).not.toContain(box.mcpToken);
  });

  it("claims with a lease, and a second claim gets nothing", async () => {
    const box = await newInbox();
    await tool(box, "add_article", { url: "https://example.com/a", title: "A", queue: "next" });
    await tool(box, "add_feed", { url: "https://example.com/feed.xml", auto_queue: true });

    const first = await (await app(box, "/v1/inbox/claim", {})).json<any>();
    expect(first.requests).toHaveLength(2);
    expect(first.requests[0]).toMatchObject({ kind: "add_article", url: "https://example.com/a", title: "A", queue: "next", autoQueue: false });
    expect(first.requests[1]).toMatchObject({ kind: "add_feed", url: "https://example.com/feed.xml", queue: "none", autoQueue: true });
    expect(first.requests[0].id).toMatch(/^req_/);
    expect(first.requests[0].createdAt).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);

    const second = await (await app(box, "/v1/inbox/claim", { limit: 50 })).json<any>();
    expect(second.requests).toEqual([]);

    // Once the lease runs out another device can take them.
    await env.DB.prepare("UPDATE requests SET leased_until = 0 WHERE inbox_id = ?").bind(box.inboxId).run();
    const third = await (await app(box, "/v1/inbox/claim", { limit: 1 })).json<any>();
    expect(third.requests.map((r: any) => r.id)).toEqual([first.requests[0].id]);
  });

  it("records results, which list_requests reports", async () => {
    const box = await newInbox();
    const a = (await tool(box, "add_article", { url: "https://example.com/a" })).structuredContent;
    const f = (await tool(box, "add_feed", { url: "https://example.com" })).structuredContent;
    expect(a.status).toBe("pending");
    await app(box, "/v1/inbox/claim", {});

    const res = await app(box, "/v1/inbox/results", {
      results: [
        { id: a.id, status: "done", message: "Added, third in your queue", title: "An Article" },
        { id: f.id, status: "failed", message: "That feed couldn't be found" },
        { id: "req_nope", status: "done" },
      ],
    });
    expect(await res.json()).toEqual({ updated: 2 });
    // A duplicate report from a second device changes nothing.
    expect(await (await app(box, "/v1/inbox/results", { results: [{ id: a.id, status: "failed" }] })).json()).toEqual({ updated: 0 });

    const all = await tool(box, "list_requests");
    expect(all.structuredContent.requests.map((r: any) => r.status)).toEqual(["failed", "done"]);
    expect(all.structuredContent.requests[1]).toMatchObject({ message: "Added, third in your queue", resultTitle: "An Article" });
    expect(all.content[0].text).toContain("That feed couldn't be found");
    const failed = await tool(box, "list_requests", { status: "failed" });
    expect(failed.structuredContent.requests).toHaveLength(1);
    expect(await (await app(box, "/v1/inbox/claim", {})).json()).toEqual({ requests: [] });
  });

  it("rotates the MCP address and the old one stops working", async () => {
    const box = await newInbox();
    const res = await app(box, "/v1/inbox/rotate", {});
    const { mcpToken, mcpUrl } = await res.json<any>();
    expect(mcpToken).not.toBe(box.mcpToken);
    expect(mcpUrl).toBe(`${BASE}/mcp/${mcpToken}`);
    expect((await rpc(box.mcpUrl, "tools/list")).status).toBe(404);
    expect((await rpc(mcpUrl, "tools/list")).status).toBe(200);
  });

  it("deletes the inbox and its requests", async () => {
    const box = await newInbox();
    await tool(box, "add_article", { url: "https://example.com/a" });
    expect((await app(box, "/v1/inbox", undefined, "DELETE")).status).toBe(204);
    expect((await app(box, "/v1/inbox/claim", {})).status).toBe(401);
    expect((await rpc(box.mcpUrl, "tools/list")).status).toBe(404);
    const left = await env.DB.prepare("SELECT COUNT(*) AS n FROM requests WHERE inbox_id = ?").bind(box.inboxId).first<any>();
    expect(left.n).toBe(0);
  });

  it("refuses bad keys, bad bodies and oversized bodies", async () => {
    const box = await newInbox();
    expect((await call("/v1/inbox/claim", { method: "POST", body: "{}" })).status).toBe(401);
    expect((await app({ ...box, appKey: "ra_wrong" }, "/v1/inbox/claim", {})).status).toBe(401);
    const bad = await call("/v1/inbox/claim", { method: "POST", headers: { Authorization: `Bearer ${box.appKey}` }, body: "{nope" });
    expect(bad.status).toBe(400);
    expect(await bad.json()).toMatchObject({ error: "invalid_json" });
    const badStatus = await app(box, "/v1/inbox/results", { results: [{ id: "req_x", status: "maybe" }] });
    expect(badStatus.status).toBe(400);
    expect(await badStatus.json()).toMatchObject({ error: "invalid_request" });
    expect((await app(box, "/v1/inbox/results", { results: [{ id: "x".repeat(70_000), status: "done" }] })).status).toBe(413);
    expect((await call("/v1/inbox/claim", { method: "GET" })).status).toBe(405);
  });

  it("allows 10 new inboxes an hour per IP", async () => {
    for (let i = 0; i < 10; i++) await newInbox("192.0.2.1");
    const res = await call("/v1/inboxes", { method: "POST", headers: { "CF-Connecting-IP": "192.0.2.1" }, body: "{}" });
    expect(res.status).toBe(429);
    expect(await res.json()).toMatchObject({ error: "rate_limited" });
    await newInbox("192.0.2.2");
  });
});

describe("MCP", () => {
  it("serves 2025-11-25: initialize, initialized, ping, tools/list", async () => {
    const box = await newInbox();
    const init = await rpc(box.mcpUrl, "initialize", {
      protocolVersion: "2025-11-25",
      capabilities: {},
      clientInfo: { name: "test", version: "1" },
    }, "none");
    expect(init.status).toBe(200);
    expect(init.body.result).toMatchObject({ protocolVersion: "2025-11-25", capabilities: { tools: {} }, serverInfo: { name: "readio" } });

    const older = await rpc(box.mcpUrl, "initialize", { protocolVersion: "2025-06-18" }, "none");
    expect(older.body.result.protocolVersion).toBe("2025-06-18");
    const unknown = await rpc(box.mcpUrl, "initialize", { protocolVersion: "2024-11-05" }, "none");
    expect(unknown.body.result.protocolVersion).toBe("2025-11-25");

    const note = await exports.default.fetch(
      new Request(box.mcpUrl, { method: "POST", body: JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) }),
    );
    expect(note.status).toBe(202);
    expect(await note.text()).toBe("");

    expect((await rpc(box.mcpUrl, "ping", {}, "2025-11-25")).body.result).toEqual({});
    const list = await rpc(box.mcpUrl, "tools/list", {}, "2025-11-25");
    expect(list.body.result.tools.map((t: any) => t.name)).toEqual(["add_article", "add_feed", "list_requests", "cancel_request"]);
    expect(list.body.result.resultType).toBeUndefined();
    const lr = list.body.result.tools[2];
    expect(lr.annotations.readOnlyHint).toBe(true);
    expect(list.body.result.tools[0].description).toContain("list_requests");
    expect(list.body.result.tools[0].inputSchema.required).toEqual(["url"]);

    const added = await rpc(box.mcpUrl, "tools/call", { name: "add_article", arguments: { url: "https://example.com/x" } }, "2025-11-25");
    expect(added.body.result.isError).toBeFalsy();
  });

  it("serves 2026-07-28: server/discover and tools/call without a handshake", async () => {
    const box = await newInbox();
    const discover = await rpc(box.mcpUrl, "server/discover");
    expect(discover.status).toBe(200);
    expect(discover.body.result).toMatchObject({
      resultType: "complete",
      supportedVersions: expect.arrayContaining([MODERN, "2025-11-25", "2025-06-18"]),
      capabilities: { tools: {} },
      _meta: { "io.modelcontextprotocol/serverInfo": { name: "readio" } },
    });
    expect(discover.body.result.ttlMs).toBeGreaterThanOrEqual(0);

    const list = await rpc(box.mcpUrl, "tools/list");
    expect(list.body.result).toMatchObject({ resultType: "complete", cacheScope: "private" });
    expect(list.body.result.ttlMs).toBeGreaterThan(0);

    const added = await rpc(box.mcpUrl, "tools/call", { name: "add_article", arguments: { url: "https://example.com/y", queue: "last" } });
    expect(added.body.result).toMatchObject({ resultType: "complete", structuredContent: { kind: "add_article", queue: "last", status: "pending" } });
    expect(added.body.result.content[0].text).toContain("list_requests");
    expect(added.body.result._meta["io.modelcontextprotocol/serverInfo"].name).toBe("readio");
  });

  it("rejects unsupported versions, header mismatches and unknown methods", async () => {
    const box = await newInbox();
    const res = await exports.default.fetch(
      new Request(box.mcpUrl, {
        method: "POST",
        body: JSON.stringify({
          jsonrpc: "2.0", id: 7, method: "tools/list",
          params: { _meta: { "io.modelcontextprotocol/protocolVersion": "1900-01-01" } },
        }),
      }),
    );
    expect(res.status).toBe(400);
    expect(await res.json()).toMatchObject({ id: 7, error: { code: -32022, data: { requested: "1900-01-01", supported: expect.arrayContaining([MODERN]) } } });

    const mismatch = await exports.default.fetch(
      new Request(box.mcpUrl, {
        method: "POST",
        headers: { "Mcp-Method": "tools/call" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }),
      }),
    );
    expect(mismatch.status).toBe(400);
    expect((await mismatch.json<any>()).error.code).toBe(-32020);

    const missing = await rpc(box.mcpUrl, "resources/list");
    expect(missing.status).toBe(404);
    expect(missing.body.error.code).toBe(-32601);
    const unknownTool = await rpc(box.mcpUrl, "tools/call", { name: "nope", arguments: {} });
    expect(unknownTool.body.error.code).toBe(-32602);
  });

  it("answers 404 for an unknown token, 405 for GET, and CORS preflight", async () => {
    const box = await newInbox();
    expect((await rpc(`${BASE}/mcp/rk_doesnotexist`, "tools/list")).status).toBe(404);
    expect((await rpc(`${BASE}/mcp/whatever`, "tools/list")).status).toBe(404);
    const get = await exports.default.fetch(new Request(box.mcpUrl));
    expect(get.status).toBe(405);
    const pre = await exports.default.fetch(new Request(box.mcpUrl, { method: "OPTIONS", headers: { Origin: "https://x.test" } }));
    expect(pre.status).toBe(204);
    expect(pre.headers.get("Access-Control-Allow-Origin")).toBe("*");
    const post = await exports.default.fetch(
      new Request(box.mcpUrl, {
        method: "POST",
        headers: { "Content-Type": "text/plain", Origin: "https://x.test" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping", params: {} }),
      }),
    );
    expect(post.status).toBe(200);
    expect(post.headers.get("Access-Control-Allow-Origin")).toBe("*");
  });

  it("returns validation problems as tool errors", async () => {
    const box = await newInbox();
    const cases: [string, Record<string, unknown>, string][] = [
      ["add_article", {}, "url is required"],
      ["add_article", { url: "ftp://example.com/a" }, "http"],
      ["add_article", { url: "not a url" }, "valid web address"],
      ["add_article", { url: `https://example.com/${"a".repeat(2050)}` }, "2,048"],
      ["add_article", { url: "https://example.com", title: "t".repeat(301) }, "300"],
      ["add_article", { url: "https://example.com", queue: "first" }, "queue"],
      ["add_feed", { url: "javascript:alert(1)" }, "http"],
      ["list_requests", { limit: 500 }, "limit"],
      ["cancel_request", { id: "req_missing" }, "No request"],
    ];
    for (const [name, args, text] of cases) {
      const result = await tool(box, name, args);
      expect(result.isError, `${name} ${JSON.stringify(args)}`).toBe(true);
      expect(result.content[0].text).toContain(text);
    }
    const big = await exports.default.fetch(new Request(box.mcpUrl, { method: "POST", body: "x".repeat(70_000) }));
    expect(big.status).toBe(413);
  });

  it("cancels pending requests, but not ones being applied or finished", async () => {
    const box = await newInbox();
    const a = (await tool(box, "add_article", { url: "https://example.com/a" })).structuredContent;
    const cancelled = await tool(box, "cancel_request", { id: a.id });
    expect(cancelled.isError).toBeFalsy();
    expect((await tool(box, "list_requests")).structuredContent.requests).toEqual([]);

    const b = (await tool(box, "add_article", { url: "https://example.com/b" })).structuredContent;
    await app(box, "/v1/inbox/claim", {});
    const busy = await tool(box, "cancel_request", { id: b.id });
    expect(busy.isError).toBe(true);
    expect(busy.content[0].text).toContain("applying");
    await app(box, "/v1/inbox/results", { results: [{ id: b.id, status: "done" }] });
    expect((await tool(box, "cancel_request", { id: b.id })).content[0].text).toContain("already done");

    // Another inbox can't touch it.
    const other = await newInbox();
    expect((await tool(other, "cancel_request", { id: b.id })).content[0].text).toContain("No request");
  });

  it("limits adds to 60 a minute and 500 pending", async () => {
    const box = await newInbox();
    for (let i = 0; i < 60; i++) expect((await tool(box, "add_article", { url: `https://example.com/${i}` })).isError).toBeFalsy();
    const limited = await tool(box, "add_article", { url: "https://example.com/61" });
    expect(limited.isError).toBe(true);
    expect(limited.content[0].text).toContain("60 a minute");

    const full = await newInbox();
    const now = Date.now();
    const insert = env.DB.prepare(
      "INSERT INTO requests (id, inbox_id, kind, url, created_at, updated_at) VALUES (?, ?, 'add_article', 'https://e.com', ?, ?)",
    );
    await env.DB.batch(Array.from({ length: 500 }, (_, i) => insert.bind(`req_f${i}`, full.inboxId, now, now)));
    const refused = await tool(full, "add_feed", { url: "https://example.com/feed" });
    expect(refused.isError).toBe(true);
    expect(refused.content[0].text).toContain("500");
  });
});

describe("cleanup", () => {
  it("drops old requests and abandoned inboxes", async () => {
    const day = 86_400_000;
    const now = Date.now();
    const live = await newInbox();
    const stale = await newInbox();
    await env.DB.prepare("UPDATE inboxes SET created_at = ?, last_claim_at = ? WHERE id = ?").bind(now - 400 * day, now - 366 * day, stale.inboxId).run();
    const insert = env.DB.prepare(
      "INSERT INTO requests (id, inbox_id, kind, url, status, created_at, updated_at) VALUES (?, ?, 'add_article', 'https://e.com', ?, ?, ?)",
    );
    await env.DB.batch([
      insert.bind("req_old_done", live.inboxId, "done", now - 40 * day, now - 31 * day),
      insert.bind("req_new_done", live.inboxId, "done", now - 40 * day, now - 29 * day),
      insert.bind("req_old_pending", live.inboxId, "pending", now - 91 * day, now - 91 * day),
      insert.bind("req_new_pending", live.inboxId, "pending", now - 89 * day, now - 89 * day),
      insert.bind("req_stale", stale.inboxId, "pending", now - day, now - day),
    ]);

    const ctx = createExecutionContext();
    await worker.scheduled(createScheduledController(), env, ctx);
    await waitOnExecutionContext(ctx);

    const ids = (await env.DB.prepare("SELECT id FROM requests WHERE id IN ('req_old_done','req_new_done','req_old_pending','req_new_pending','req_stale') ORDER BY id").all<any>()).results.map((r) => r.id);
    expect(ids).toEqual(["req_new_done", "req_new_pending"]);
    expect(await env.DB.prepare("SELECT id FROM inboxes WHERE id = ?").bind(stale.inboxId).first()).toBeNull();
    expect(await env.DB.prepare("SELECT id FROM inboxes WHERE id = ?").bind(live.inboxId).first()).not.toBeNull();
  });
});
