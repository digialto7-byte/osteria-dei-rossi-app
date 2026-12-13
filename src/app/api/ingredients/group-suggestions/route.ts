import { withApi } from "@/lib/api/with-api";
import { groupSuggestions } from "@/server/master/ingredient-groups";

/** «Suggerisci gruppi»: suggestions only, nothing is written. */
export const GET = withApi({ roles: ["owner", "admin"] }, async ({ supabase }) =>
  Response.json({ suggestions: await groupSuggestions(supabase) }),
);
