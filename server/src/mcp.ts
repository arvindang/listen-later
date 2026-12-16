import * as inbox from "./inbox";
import { HttpError, InvalidInput, checkEnum, checkText, checkUrl, json, readBody } from "./util";

/** Stateless Streamable HTTP, JSON only. Speaks 2026-07-28 (per-request _meta) and the initialize-based versions. */
export const MODERN = "2026-07-28";
export const LEGACY = ["2025-11-25", "2025-06-18"];
const SUPPORTED = [MODERN, ...LEGACY];
const META_VERSION = "io.modelcontextprotocol/protocolVersion";
const SERVER_INFO = { name: "readio", title: "Readio", version: "1.0.0" };

export const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers":
    "Content-Type, Accept, Authorization, MCP-Protocol-Version, Mcp-Method, Mcp-Name, Mcp-Session-Id, Last-Event-ID",
  "Access-Control-Max-Age": "86400",
};

const INSTRUCTIONS =
  "Readio is a read-it-later app that reads articles aloud. These tools leave requests in the person's Readio inbox. " +
  "The Readio app applies them the next time it opens or refreshes in the background, usually within minutes on a " +
  "phone in use, so a new request is pending at first. Don't tell the person something was added or followed until " +
  "list_requests shows it as done; until then say it was sent to Readio.";

const LATER =
  "Readio applies the request the next time the app opens, usually within minutes on a phone in use, so it starts " +
  "out pending. Check list_requests before telling the person it's done.";

const TOOLS = [
  {
    name: "add_article",
    title: "Add an article to Readio",
    description:
      "Save a web article to the person's Readio library, where it can be listened to. queue \"next\" also plays it " +
      `next in the listening queue, "last" adds it to the end of the queue, "none" (default) only saves it. ${LATER}`,
    inputSchema: {
      type: "object",
      properties: {
        url: { type: "string", description: "The article's web address (http or https)." },
        title: { type: "string", maxLength: 300, description: "The article's title, if known." },
        queue: { type: "string", enum: ["none", "next", "last"], default: "none" },
      },
      required: ["url"],
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
  },
  {
    name: "add_feed",
    title: "Follow a feed in Readio",
    description:
      "Follow an RSS or Atom feed in Readio, so new posts arrive in the library. A site's address works too; Readio " +
      `finds its feed. auto_queue also puts new posts in the listening queue. ${LATER}`,
    inputSchema: {
      type: "object",
      properties: {
        url: { type: "string", description: "The feed's or the site's web address (http or https)." },
        auto_queue: { type: "boolean", default: false, description: "Put new posts in the listening queue." },
      },
      required: ["url"],
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
  },
  {
    name: "list_requests",
    title: "List Readio requests",
    description:
      "List requests sent to Readio, newest first, with what happened: pending (Readio hasn't opened yet), done or " +
      "failed, with Readio's message. Use it to confirm a request was applied before saying so.",
    inputSchema: {
      type: "object",
      properties: {
        status: { type: "string", enum: ["pending", "done", "failed", "all"], default: "all" },
        limit: { type: "integer", minimum: 1, maximum: 100, default: 20 },
      },
    },
    annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false },
  },
  {
    name: "cancel_request",
    title: "Cancel a Readio request",
    description: "Withdraw a request Readio hasn't picked up yet. Requests that are done or failed can't be cancelled.",
    inputSchema: {
      type: "object",
      properties: { id: { type: "string", description: "The request's id, like req_…" } },
      required: ["id"],
    },
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
  },
];

type Args = Record<string, unknown>;
type ToolResult = { content: { type: "text"; text: string }[]; structuredContent?: unknown; isError?: boolean };

const ok = (text: string, structuredContent: unknown): ToolResult => ({
  content: [{ type: "text", text }],
  structuredContent,
});

function describe(r: inbox.Row, now: number): string {
  const what = r.title ? `"${r.title}" ${r.url}` : r.url;
  let state: string = r.status;
  if (r.status === "pending")
    state = r.leased_until && r.leased_until > now ? "pending (Readio is applying it)" : "pending (waiting for Readio to open)";
  if (r.message) state += `: ${r.message}`;
  if (r.result_title && r.result_title !== r.title) state += ` [${r.result_title}]`;
  return `${r.id} ${r.kind} ${what}: ${state}`;
}

async function callTool(db: D1Database, inboxId: string, name: string, args: Args): Promise<ToolResult> {
  const now = Date.now();
  switch (name) {
    case "add_article": {
      const queue = checkEnum(args.queue, "queue", ["none", "next", "last"] as const, "none");
      const url = checkUrl(args.url);
      const title = checkText(args.title, "title", 300);
      const row = await inbox.add(db, inboxId, { kind: "add_article", url, title, queue }, now);
      const where = { none: "saved to the library", next: "played next", last: "added to the end of the queue" }[queue];
      return ok(`Sent to Readio as ${row.id}: ${url} will be ${where} when the app next opens. Check list_requests to confirm.`, inbox.toolRequest(row));
    }
    case "add_feed": {
      const url = checkUrl(args.url);
      if (args.auto_queue != null && typeof args.auto_queue !== "boolean") throw new InvalidInput("auto_queue must be true or false.");
      const row = await inbox.add(db, inboxId, { kind: "add_feed", url, autoQueue: !!args.auto_queue }, now);
      return ok(`Sent to Readio as ${row.id}: it will follow ${url} when the app next opens. Check list_requests to confirm.`, inbox.toolRequest(row));
    }
    case "list_requests": {
      const status = checkEnum(args.status, "status", ["pending", "done", "failed", "all"] as const, "all");
      const limit = args.limit ?? 20;
      if (typeof limit !== "number" || !Number.isInteger(limit) || limit < 1 || limit > 100)
        throw new InvalidInput("limit must be a whole number from 1 to 100.");
      const rows = await inbox.list(db, inboxId, status, limit);
      const text = rows.length
        ? `${rows.length} request${rows.length === 1 ? "" : "s"}, newest first:\n${rows.map((r) => describe(r, now)).join("\n")}`
        : status === "all" ? "No requests yet." : `No ${status} requests.`;
      return ok(text, { requests: rows.map(inbox.toolRequest) });
    }
    case "cancel_request": {
      if (typeof args.id !== "string" || !args.id) throw new InvalidInput("id is required.");
      if (await inbox.cancel(db, inboxId, args.id, now)) return ok(`Cancelled ${args.id}.`, { id: args.id, cancelled: true });
      const row = await inbox.find(db, inboxId, args.id);
      if (!row) throw new InvalidInput(`No request with id ${args.id}.`);
      throw new InvalidInput(
        row.status === "pending"
          ? `Readio is applying ${args.id} right now, so it can't be cancelled.`
          : `${args.id} is already ${row.status}, so it can't be cancelled.`,
      );
    }
  }
  throw new Error("unreachable");
}

class RpcError extends Error {
  constructor(readonly code: number, message: string, readonly status = 400, readonly data?: unknown) {
    super(message);
  }
}

const rpcError = (id: unknown, e: RpcError) =>
  json({ jsonrpc: "2.0", id: id ?? null, error: { code: e.code, message: e.message, ...(e.data ? { data: e.data } : {}) } }, e.status, CORS);

/** `Mcp-Name` may be sent as =?base64?…?= when it isn't plain ASCII. */
function decodeHeader(v: string): string {
  const m = v.match(/^=\?base64\?(.*)\?=$/);
  if (!m) return v;
  try {
    return new TextDecoder().decode(Uint8Array.from(atob(m[1]), (c) => c.charCodeAt(0)));
  } catch {
    return v;
  }
}

export async function handleMcp(req: Request, db: D1Database, token: string): Promise<Response> {
  const found = await inbox.inboxForToken(db, token);
  if (!found) return json({ error: "not_found", message: "Unknown address." }, 404, CORS);
  if (req.method !== "POST")
    return json({ error: "method_not_allowed", message: "Use POST." }, 405, { ...CORS, Allow: "POST, OPTIONS" });

  let msg: any;
  try {
    msg = JSON.parse(await readBody(req));
  } catch (e) {
    if (e instanceof HttpError) return rpcError(null, new RpcError(-32600, e.message, e.status));
    return rpcError(null, new RpcError(-32700, "Parse error"));
  }
  if (Array.isArray(msg)) return rpcError(null, new RpcError(-32600, "Batches aren't supported; send one message per POST."));
  if (!msg || typeof msg !== "object" || msg.jsonrpc !== "2.0") return rpcError(null, new RpcError(-32600, "Invalid request"));
  // Notifications (notifications/initialized and the like) and stray responses need no answer.
  if (!("id" in msg)) return new Response(null, { status: 202, headers: CORS });
  const id = msg.id;
  if ((typeof id !== "string" && typeof id !== "number") || typeof msg.method !== "string")
    return rpcError(null, new RpcError(-32600, "Invalid request"));

  try {
    const result = await dispatch(msg, req.headers, db, found.id);
    return json({ jsonrpc: "2.0", id, result }, 200, CORS);
  } catch (e) {
    if (e instanceof RpcError) return rpcError(id, e);
    throw e;
  }
}

async function dispatch(msg: any, headers: Headers, db: D1Database, inboxId: string) {
  const method: string = msg.method;
  const params = msg.params && typeof msg.params === "object" ? msg.params : {};

  // Headers mirror the body for intermediaries. Missing ones are tolerated; contradicting ones are not.
  const mismatch = (what: string) => new RpcError(-32020, `Header mismatch: ${what} doesn't match the request body.`);
  const hMethod = headers.get("Mcp-Method");
  if (hMethod && hMethod !== method) throw mismatch("Mcp-Method");
  const hName = headers.get("Mcp-Name");
  if (hName && (params.name ?? params.uri) !== undefined && decodeHeader(hName) !== (params.name ?? params.uri)) throw mismatch("Mcp-Name");
  const metaVersion = params._meta?.[META_VERSION];
  const headerVersion = headers.get("MCP-Protocol-Version");
  if (metaVersion && headerVersion && metaVersion !== headerVersion) throw mismatch("MCP-Protocol-Version");

  if (method === "initialize") {
    // The legacy handshake: answer with the client's version if we speak it, else our newest legacy one.
    const asked = params.protocolVersion;
    return {
      protocolVersion: LEGACY.includes(asked) ? asked : LEGACY[0],
      capabilities: { tools: {} },
      serverInfo: SERVER_INFO,
      instructions: INSTRUCTIONS,
    };
  }

  const version = metaVersion ?? headerVersion ?? undefined;
  if (version !== undefined && !SUPPORTED.includes(version))
    throw new RpcError(-32022, "Unsupported protocol version", 400, { supported: SUPPORTED, requested: version });
  const modern = version === MODERN;
  // Modern results say what they are and who answered; legacy clients get the plain shape.
  const done = (result: Record<string, unknown>) =>
    modern ? { resultType: "complete", ...result, _meta: { "io.modelcontextprotocol/serverInfo": SERVER_INFO } } : result;
  const cache = { ttlMs: 3_600_000, cacheScope: "private" };

  switch (method) {
    case "server/discover":
      return done({ supportedVersions: SUPPORTED, capabilities: { tools: {} }, instructions: INSTRUCTIONS, ...cache });
    case "ping":
      return done({});
    case "tools/list":
      return done(modern ? { tools: TOOLS, ...cache } : { tools: TOOLS });
    case "tools/call": {
      if (!TOOLS.some((t) => t.name === params.name)) throw new RpcError(-32602, `Unknown tool: ${params.name}`, 200);
      const args = params.arguments ?? {};
      if (typeof args !== "object" || Array.isArray(args)) throw new RpcError(-32602, "arguments must be an object", 200);
      let result: ToolResult;
      try {
        result = await callTool(db, inboxId, params.name, args);
      } catch (e) {
        // Mistakes the model can fix come back as tool results it can read, not protocol errors.
        if (e instanceof InvalidInput || e instanceof HttpError)
          result = { content: [{ type: "text", text: e.message }], isError: true };
        else throw e;
      }
      return done({ ...result });
    }
  }
  throw new RpcError(-32601, `Method not found: ${method}`, modern ? 404 : 200);
}
