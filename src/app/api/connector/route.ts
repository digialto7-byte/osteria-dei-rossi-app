import { withApi } from "@/lib/api/with-api";
import { readConnector } from "@/server/connector/service";

/** The Claude connector section of Impostazioni (MCP plan §6): the switch, the grants and the help block's two settings. Owner and admin only. */
export const GET = withApi(
  { roles: ["owner", "admin"], feature: "connector" },
  async ({ supabase }) => Response.json(await readConnector(supabase)),
);
