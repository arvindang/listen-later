import * as inbox from "./inbox";
import { HttpError, InvalidInput, checkText, json, readBody } from "./util";

/** JSON body as an object; an empty body counts as {}. */
async function body(req: Request): Promise<Record<string, unknown>> {
  const text = await readBody(req);
  if (!text.trim()) return {};
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    throw new HttpError(400, "invalid_json", "The body isn't valid JSON.");
  }
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new HttpError(400, "invalid_json", "The body must be a JSON object.");
  return value as Record<string, unknown>;
}

async function auth(req: Request, db: D1Database): Promise<string> {
  const key = req.headers.get("Authorization")?.match(/^Bearer\s+(\S+)$/i)?.[1];
  const found = key ? await inbox.inboxForAppKey(db, key) : null;
  if (!found) throw new HttpError(401, "unauthorized", "Missing or unknown app key.");
  return found.id;
}

const clip = (v: unknown, max: number) => (typeof v === "string" ? v.slice(0, max) : v);

function parseResults(value: unknown): inbox.Result[] {
  if (!Array.isArray(value)) throw new InvalidInput("results must be an array.");
  if (value.length > inbox.MAX_PENDING) throw new InvalidInput(`At most ${inbox.MAX_PENDING} results at a time.`);
  return value.map((r, i) => {
    if (!r || typeof r !== "object" || typeof r.id !== "string") throw new InvalidInput(`results[${i}].id is required.`);
    if (r.status !== "done" && r.status !== "failed")
      throw new InvalidInput(`results[${i}].status must be "done" or "failed".`);
    // Clip rather than refuse long text, so a report from the app always lands.
    return {
      id: r.id,
      status: r.status,
      message: checkText(clip(r.message, 1000), `results[${i}].message`, 1000),
      title: checkText(clip(r.title, 300), `results[${i}].title`, 300),
    };
  });
}

/** The app's `/v1` routes from docs/MCP.md. */
export async function handleApi(req: Request, db: D1Database, path: string): Promise<Response> {
  const route = `${req.method} ${path.replace(/\/+$/, "")}`;
  const now = Date.now();
  const origin = new URL(req.url).origin;
  try {
    switch (route) {
      case "POST /v1/inboxes": {
        await body(req);
        const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
        const created = await inbox.createInbox(db, ip, now);
        return json({ ...created, mcpUrl: inbox.mcpUrl(origin, created.mcpToken) }, 201);
      }
      case "POST /v1/inbox/claim": {
        const id = await auth(req, db);
        const { limit = 50 } = await body(req);
        if (typeof limit !== "number" || !Number.isFinite(limit)) throw new InvalidInput("limit must be a number.");
        const rows = await inbox.claim(db, id, Math.min(100, Math.max(1, Math.floor(limit))), now);
        return json({ requests: rows.map(inbox.appRequest) });
      }
      case "POST /v1/inbox/results": {
        const id = await auth(req, db);
        const results = parseResults((await body(req)).results);
        return json({ updated: await inbox.report(db, id, results, now) });
      }
      case "POST /v1/inbox/rotate": {
        const id = await auth(req, db);
        await body(req);
        const mcpToken = await inbox.rotate(db, id);
        return json({ mcpToken, mcpUrl: inbox.mcpUrl(origin, mcpToken) });
      }
      case "DELETE /v1/inbox": {
        await inbox.deleteInbox(db, await auth(req, db));
        return new Response(null, { status: 204 });
      }
    }
    const known = ["/v1/inboxes", "/v1/inbox/claim", "/v1/inbox/results", "/v1/inbox/rotate", "/v1/inbox"];
    if (known.includes(path.replace(/\/+$/, "")))
      throw new HttpError(405, "method_not_allowed", `${req.method} isn't supported here.`);
    throw new HttpError(404, "not_found", "No such route.");
  } catch (e) {
    if (e instanceof InvalidInput) return json({ error: "invalid_request", message: e.message }, 400);
    if (e instanceof HttpError) return json({ error: e.code, message: e.message }, e.status);
    throw e;
  }
}
