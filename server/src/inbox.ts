import { HttpError, isoTime, randomId, sha256 } from "./util";

export const LEASE_MS = 5 * 60_000;
export const MAX_PENDING = 500;
export const ADDS_PER_MINUTE = 60;
export const INBOXES_PER_HOUR = 10;
const DAY = 86_400_000;

export type Kind = "add_article" | "add_feed";
export type Queue = "none" | "next" | "last";
export type Status = "pending" | "done" | "failed";

export interface Row {
  id: string;
  inbox_id: string;
  kind: Kind;
  url: string;
  title: string | null;
  queue: Queue;
  auto_queue: number;
  status: Status;
  message: string | null;
  result_title: string | null;
  created_at: number;
  updated_at: number;
  leased_until: number | null;
}

export interface NewRequest {
  kind: Kind;
  url: string;
  title?: string | null;
  queue?: Queue;
  autoQueue?: boolean;
}

/** The Request the app claims. queue and autoQueue are always present so either kind decodes the same way. */
export function appRequest(r: Row) {
  return {
    id: r.id,
    kind: r.kind,
    url: r.url,
    ...(r.title ? { title: r.title } : {}),
    queue: r.queue,
    autoQueue: !!r.auto_queue,
    createdAt: isoTime(r.created_at),
  };
}

/** What the assistant sees from list_requests and the add tools. */
export function toolRequest(r: Row) {
  return {
    id: r.id,
    kind: r.kind,
    url: r.url,
    ...(r.title ? { title: r.title } : {}),
    ...(r.kind === "add_article" ? { queue: r.queue } : { autoQueue: !!r.auto_queue }),
    status: r.status,
    ...(r.message ? { message: r.message } : {}),
    ...(r.result_title ? { resultTitle: r.result_title } : {}),
    createdAt: isoTime(r.created_at),
    ...(r.status !== "pending" ? { finishedAt: isoTime(r.updated_at) } : {}),
  };
}

export const mcpUrl = (origin: string, token: string) => `${origin}/mcp/${token}`;

/** Counts one hit in a fixed window and says whether it's within the limit. */
async function allow(db: D1Database, key: string, windowMs: number, limit: number, now: number) {
  const start = now - (now % windowMs);
  const row = await db
    .prepare(
      `INSERT INTO rate_limits (key, window_start, count) VALUES (?1, ?2, 1)
       ON CONFLICT (key) DO UPDATE SET
         count = CASE WHEN window_start = ?2 THEN count + 1 ELSE 1 END, window_start = ?2
       RETURNING count`,
    )
    .bind(key, start)
    .first<{ count: number }>();
  return (row?.count ?? 0) <= limit;
}

export async function createInbox(db: D1Database, ip: string, now: number) {
  if (!(await allow(db, `new:${await sha256(ip)}`, 3_600_000, INBOXES_PER_HOUR, now)))
    throw new HttpError(429, "rate_limited", "Too many new inboxes from this address. Try again in an hour.");
  const inboxId = randomId("ib_", 16);
  const appKey = randomId("ra_");
  const mcpToken = randomId("rk_");
  await db
    .prepare("INSERT INTO inboxes (id, app_key_hash, mcp_token_hash, created_at) VALUES (?, ?, ?, ?)")
    .bind(inboxId, await sha256(appKey), await sha256(mcpToken), now)
    .run();
  return { inboxId, appKey, mcpToken };
}

export async function inboxForAppKey(db: D1Database, appKey: string) {
  if (!appKey.startsWith("ra_")) return null;
  return db.prepare("SELECT id FROM inboxes WHERE app_key_hash = ?").bind(await sha256(appKey)).first<{ id: string }>();
}

export async function inboxForToken(db: D1Database, token: string) {
  if (!token.startsWith("rk_")) return null;
  return db.prepare("SELECT id FROM inboxes WHERE mcp_token_hash = ?").bind(await sha256(token)).first<{ id: string }>();
}

export async function rotate(db: D1Database, inboxId: string) {
  const mcpToken = randomId("rk_");
  await db.prepare("UPDATE inboxes SET mcp_token_hash = ? WHERE id = ?").bind(await sha256(mcpToken), inboxId).run();
  return mcpToken;
}

export async function deleteInbox(db: D1Database, inboxId: string) {
  await db.batch([
    db.prepare("DELETE FROM requests WHERE inbox_id = ?").bind(inboxId),
    db.prepare("DELETE FROM inboxes WHERE id = ?").bind(inboxId),
  ]);
}

/** Leases up to `limit` free pending requests in one statement, so two devices can't take the same one. */
export async function claim(db: D1Database, inboxId: string, limit: number, now: number) {
  const [, leased] = await db.batch<Row & { seq: number }>([
    db.prepare("UPDATE inboxes SET last_claim_at = ? WHERE id = ?").bind(now, inboxId),
    db
      .prepare(
        `UPDATE requests SET leased_until = ?1 WHERE id IN (
           SELECT id FROM requests
           WHERE inbox_id = ?2 AND status = 'pending' AND (leased_until IS NULL OR leased_until <= ?3)
           ORDER BY created_at, rowid LIMIT ?4)
         RETURNING *, rowid AS seq`,
      )
      .bind(now + LEASE_MS, inboxId, now, limit),
  ]);
  return leased.results.sort((a, b) => a.created_at - b.created_at || a.seq - b.seq);
}

export interface Result {
  id: string;
  status: "done" | "failed";
  message: string | null;
  title: string | null;
}

/** Only pending requests change, so a late duplicate report can't overwrite the first. */
export async function report(db: D1Database, inboxId: string, results: Result[], now: number) {
  if (!results.length) return 0;
  const done = await db.batch(
    results.map((r) =>
      db
        .prepare(
          `UPDATE requests SET status = ?, message = ?, result_title = ?, updated_at = ?, leased_until = NULL
           WHERE id = ? AND inbox_id = ? AND status = 'pending'`,
        )
        .bind(r.status, r.message, r.title, now, r.id, inboxId),
    ),
  );
  return done.reduce((n, r) => n + (r.meta.changes ?? 0), 0);
}

/** Adds a request from the assistant; the caller has validated the fields. */
export async function add(db: D1Database, inboxId: string, req: NewRequest, now: number): Promise<Row> {
  if (!(await allow(db, `add:${inboxId}`, 60_000, ADDS_PER_MINUTE, now)))
    throw new HttpError(429, "rate_limited", `Too many requests: at most ${ADDS_PER_MINUTE} a minute. Try again shortly.`);
  const pending = await db
    .prepare("SELECT COUNT(*) AS n FROM requests WHERE inbox_id = ? AND status = 'pending'")
    .bind(inboxId)
    .first<{ n: number }>();
  if ((pending?.n ?? 0) >= MAX_PENDING)
    throw new HttpError(429, "inbox_full", `Readio already has ${MAX_PENDING} requests waiting. Open the Readio app so it can catch up, then try again.`);
  const row = await db
    .prepare(
      `INSERT INTO requests (id, inbox_id, kind, url, title, queue, auto_queue, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING *`,
    )
    .bind(randomId("req_", 16), inboxId, req.kind, req.url, req.title ?? null, req.queue ?? "none", req.autoQueue ? 1 : 0, now, now)
    .first<Row>();
  return row!;
}

export async function list(db: D1Database, inboxId: string, status: Status | "all", limit: number) {
  const { results } = await db
    .prepare(
      `SELECT * FROM requests WHERE inbox_id = ?1 AND (?2 = 'all' OR status = ?2)
       ORDER BY created_at DESC, rowid DESC LIMIT ?3`,
    )
    .bind(inboxId, status, limit)
    .all<Row>();
  return results;
}

export async function find(db: D1Database, inboxId: string, id: string) {
  return db.prepare("SELECT * FROM requests WHERE id = ? AND inbox_id = ?").bind(id, inboxId).first<Row>();
}

/** Deletes a request nobody is applying yet; false if it's taken, finished or unknown. */
export async function cancel(db: D1Database, inboxId: string, id: string, now: number) {
  const res = await db
    .prepare(
      `DELETE FROM requests WHERE id = ? AND inbox_id = ? AND status = 'pending'
       AND (leased_until IS NULL OR leased_until <= ?)`,
    )
    .bind(id, inboxId, now)
    .run();
  return (res.meta.changes ?? 0) > 0;
}

/** Retention from docs/MCP.md, run daily by the cron trigger. */
export async function cleanup(db: D1Database, now: number) {
  const staleInboxes = "SELECT id FROM inboxes WHERE COALESCE(last_claim_at, created_at) < ?";
  await db.batch([
    db.prepare("DELETE FROM requests WHERE status IN ('done', 'failed') AND updated_at < ?").bind(now - 30 * DAY),
    db.prepare("DELETE FROM requests WHERE status = 'pending' AND created_at < ?").bind(now - 90 * DAY),
    db.prepare(`DELETE FROM requests WHERE inbox_id IN (${staleInboxes})`).bind(now - 365 * DAY),
    db.prepare(`DELETE FROM inboxes WHERE id IN (${staleInboxes})`).bind(now - 365 * DAY),
    db.prepare("DELETE FROM rate_limits WHERE window_start < ?").bind(now - DAY),
  ]);
}
