import { metadataOptions, protectedResourceMetadata } from "@/server/connector/metadata";

/** RFC 9728 metadata, root form (MCP plan §3). */
export const GET = (request: Request) => protectedResourceMetadata()(request);
export const OPTIONS = metadataOptions;
