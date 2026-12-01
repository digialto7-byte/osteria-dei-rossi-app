import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { createIngredientBody } from "@/server/master/ingredients";

// MCP plan §14, lead condition 2: app.create_ingredient (the connector's ingredient insert) validates as POST /api/ingredients does. pgTAP 458 runs the
// cases between its parity markers through app.create_ingredient; this test runs the same cases through the route's zod schema, so the two cannot drift.
const PGTAP = join(process.cwd(), "supabase/tests/database/458_mcp_catalogue_write.test.sql");

interface ParityCase {
  n: number;
  body: unknown;
  accepted: boolean;
}

function parityCases(): ParityCase[] {
  const text = readFileSync(PGTAP, "utf8");
  const block = text.slice(text.indexOf("-- parity:begin"), text.indexOf("-- parity:end"));
  const rows = [...block.matchAll(/\((\d+), '(\{.*\})', (true|false)\)/g)];
  return rows.map((m) => ({
    n: Number(m[1]),
    body: JSON.parse(m[2]!.replaceAll("''", "'")),
    accepted: m[3] === "true",
  }));
}

describe("app.create_ingredient parity with createIngredientBody", () => {
  const cases = parityCases();

  it("reads the shared cases from pgTAP 458", () => {
    expect(cases.length).toBeGreaterThanOrEqual(15);
    expect(cases.map((c) => c.n)).toEqual(cases.map((_, i) => i + 1));
    expect(cases.some((c) => c.accepted) && cases.some((c) => !c.accepted)).toBe(true);
  });

  for (const c of cases) {
    it(`case ${c.n}: the route ${c.accepted ? "accepts" : "refuses"} it, as pgTAP expects of app.create_ingredient`, () => {
      expect(createIngredientBody.safeParse(c.body).success).toBe(c.accepted);
    });
  }
});
