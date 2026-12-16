-- Per-person inboxes for requests from AI assistants (docs/MCP.md). Keys are stored as SHA-256 hex.
CREATE TABLE inboxes (
  id TEXT PRIMARY KEY,
  app_key_hash TEXT NOT NULL UNIQUE,
  mcp_token_hash TEXT NOT NULL UNIQUE,
  created_at INTEGER NOT NULL,      -- ms since 1970
  last_claim_at INTEGER             -- the app last asked for requests; drives yearly expiry
);

CREATE TABLE requests (
  id TEXT PRIMARY KEY,
  inbox_id TEXT NOT NULL REFERENCES inboxes(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,               -- add_article | add_feed
  url TEXT NOT NULL,
  title TEXT,
  queue TEXT NOT NULL DEFAULT 'none',
  auto_queue INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'pending',  -- pending | done | failed
  message TEXT,
  result_title TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  leased_until INTEGER              -- a device is applying it until then
);
CREATE INDEX requests_inbox ON requests (inbox_id, status, created_at);

-- Fixed-window counters. Keys are "add:<inbox>" and "new:<sha256 of IP>".
CREATE TABLE rate_limits (
  key TEXT PRIMARY KEY,
  window_start INTEGER NOT NULL,
  count INTEGER NOT NULL
);
