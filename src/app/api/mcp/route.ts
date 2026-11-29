import { createConnectorMcpHandler } from "@/server/connector/mcp";

/**
 * The Claude connector's MCP endpoint (MCP plan §3, ADR-050): stateless Streamable HTTP, Node runtime, a required connector token (401 with
 * WWW-Authenticate otherwise). Not behind withApi on purpose: withApi refuses connector tokens on every other /api route (403 connector_token),
 * and this is the one route made for them. Every check that matters is in Postgres (connector_read and the booking procedures).
 */
export const runtime = "nodejs";
export const maxDuration = 60;

const handler = createConnectorMcpHandler();

export const GET = handler;
export const POST = handler;
export const DELETE = () =>
  new Response(null, { status: 405, headers: { allow: "GET, POST", "cache-control": "no-store" } });
