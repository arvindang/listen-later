import { handleApi } from "./api";
import { cleanup } from "./inbox";
import { CORS, handleMcp } from "./mcp";
import { json } from "./util";

export interface Env {
  DB: D1Database;
}

export default {
  async fetch(req, env) {
    const path = new URL(req.url).pathname;
    try {
      if (path.startsWith("/mcp/")) {
        // Browser-based MCP clients preflight before POSTing.
        if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
        return await handleMcp(req, env.DB, path.slice(5).replace(/\/+$/, ""));
      }
      if (path.startsWith("/v1/")) return await handleApi(req, env.DB, path);
      if (path === "/") return new Response("Readio inbox server. See docs/MCP.md.\n");
      return json({ error: "not_found", message: "No such route." }, 404);
    } catch (e) {
      console.error(e);
      return json({ error: "server_error", message: "Something went wrong." }, 500, path.startsWith("/mcp/") ? CORS : {});
    }
  },

  async scheduled(_controller, env, ctx) {
    ctx.waitUntil(cleanup(env.DB, Date.now()));
  },
} satisfies ExportedHandler<Env>;
