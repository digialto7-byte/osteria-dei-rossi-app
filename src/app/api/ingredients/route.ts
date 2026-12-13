import { withApi } from "@/lib/api/with-api";
import {
  createIngredientBody,
  ingredientInsert,
  ingredientSpec,
} from "@/server/master/ingredients";
import { insertRow, listRows, parseActiveFilter } from "@/server/master/resource";

/** `?use=recipe` (the recipe editor's picker) leaves out drinks for resale: they are never recipe ingredients. */
export const GET = withApi({ roles: ["owner", "admin", "chef"] }, async ({ request, supabase }) => {
  const url = new URL(request.url);
  const filters: Record<string, string> =
    url.searchParams.get("use") === "recipe" ? { is_drink: "false" } : {};
  return Response.json({
    ingredients: await listRows(supabase, ingredientSpec, parseActiveFilter(url), filters),
  });
});

export const POST = withApi(
  { roles: ["owner", "admin"], body: createIngredientBody },
  async ({ supabase, body }) =>
    Response.json(
      { ingredient: await insertRow(supabase, ingredientSpec, ingredientInsert(body)) },
      { status: 201 },
    ),
);
