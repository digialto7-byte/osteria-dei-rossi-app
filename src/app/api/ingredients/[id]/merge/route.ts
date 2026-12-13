import { ApiError } from "@/lib/api/errors";
import { withApi } from "@/lib/api/with-api";
import {
  mergeBody,
  mergeIngredients,
  mergeTargetQuery,
  previewMerge,
} from "@/server/master/merge-ingredients";
import { idParams } from "@/server/master/schemas";

// «Unisci con…»: the ingredient in the path is the SOURCE (retired afterwards), the target comes from the query or the body.
// Owner and admin only; Postgres checks the role again and reads the tenant from the token.

/** GET ?target=<id>: the preview (what would move, blockers, warnings). Writes nothing. */
export const GET = withApi(
  { roles: ["owner", "admin"], params: idParams },
  async ({ request, supabase, params }) => {
    const query = mergeTargetQuery.safeParse({
      target: new URL(request.url).searchParams.get("target") ?? undefined,
    });
    if (!query.success) {
      throw new ApiError(400, "invalid_request", "Scegli l'ingrediente con cui unire.");
    }
    return Response.json({ preview: await previewMerge(supabase, params.id, query.data.target) });
  },
);

/** POST {targetId}: the merge, one database transaction. */
export const POST = withApi(
  { roles: ["owner", "admin"], params: idParams, body: mergeBody },
  async ({ supabase, params, body }) =>
    Response.json({ merge: await mergeIngredients(supabase, params.id, body.targetId) }),
);
