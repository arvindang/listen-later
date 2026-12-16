export const MAX_BODY = 64 * 1024;

/** An error that maps straight to an HTTP answer. */
export class HttpError extends Error {
  constructor(readonly status: number, readonly code: string, message: string) {
    super(message);
  }
}

/** A bad argument; the app API answers 400, the MCP tools answer with isError. */
export class InvalidInput extends Error {}

export function json(body: unknown, status = 200, headers: HeadersInit = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...headers },
  });
}

export function base64url(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export const randomId = (prefix: string, bytes = 32) =>
  prefix + base64url(crypto.getRandomValues(new Uint8Array(bytes)));

export async function sha256(s: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Reads at most MAX_BODY bytes, without trusting Content-Length. */
export async function readBody(req: Request): Promise<string> {
  const tooLarge = new HttpError(413, "too_large", "Request bodies are limited to 64 KB.");
  if (Number(req.headers.get("Content-Length") ?? 0) > MAX_BODY) throw tooLarge;
  if (!req.body) return "";
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > MAX_BODY) {
      await reader.cancel();
      throw tooLarge;
    }
    chunks.push(value);
  }
  const all = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) {
    all.set(c, at);
    at += c.byteLength;
  }
  return new TextDecoder().decode(all);
}

export function checkUrl(value: unknown, field = "url"): string {
  if (typeof value !== "string" || !value.trim()) throw new InvalidInput(`${field} is required.`);
  let url: URL;
  try {
    url = new URL(value.trim());
  } catch {
    throw new InvalidInput(`${field} isn't a valid web address.`);
  }
  if (url.protocol !== "http:" && url.protocol !== "https:")
    throw new InvalidInput(`${field} must start with http:// or https://.`);
  if (url.href.length > 2048) throw new InvalidInput(`${field} is longer than 2,048 characters.`);
  return url.href;
}

/** Trims and folds whitespace; empty means absent. */
export function checkText(value: unknown, field: string, max: number): string | null {
  if (value == null) return null;
  if (typeof value !== "string") throw new InvalidInput(`${field} must be a string.`);
  const s = value.replace(/\s+/g, " ").trim();
  if (s.length > max) throw new InvalidInput(`${field} is longer than ${max} characters.`);
  return s || null;
}

export function checkEnum<T extends string>(value: unknown, field: string, options: readonly T[], fallback: T): T {
  if (value == null) return fallback;
  if (!options.includes(value as T)) throw new InvalidInput(`${field} must be one of: ${options.join(", ")}.`);
  return value as T;
}

/** "2026-12-16T21:30:00Z", the format in docs/MCP.md. */
export const isoTime = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");
