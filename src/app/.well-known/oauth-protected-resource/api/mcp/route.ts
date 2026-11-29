import { metadataOptions, protectedResourceMetadata } from "@/server/connector/metadata";

/** RFC 9728 metadata, path form for /api/mcp (MCP plan §3): what the 401's WWW-Authenticate resource_metadata points at. */
export const GET = (request: Request) => protectedResourceMetadata()(request);
export const OPTIONS = metadataOptions;
