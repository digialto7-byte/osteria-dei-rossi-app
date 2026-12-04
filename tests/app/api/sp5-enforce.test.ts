import { readFileSync } from "node:fs";
import { globSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  claimsFor,
  dataRpcCalls,
  fakeSupabase,
  jsonRequest,
  type FakeResult,
  type FakeSupabase,
} from "../../helpers/fake-supabase";
import { RESERVATION_SETTINGS, SET_RESERVATION_SETTINGS } from "../../helpers/reservations-data";

// SP5 PR 2 (docs/plans/2026-12-03-sp5-entitlements.md §1, §3 point 2; platform plan §10a tests 1 and 5, API half): routes name their module, a switched-off one is a 403
// in enforce and runs (logged by Postgres) in observe, and the route's own database calls are untouched.
let client: FakeSupabase;
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const settingsRoute = await import("@/app/api/settings/reservations/route");
const connectorRoute = await import("@/app/api/connector/route");
const URL_ = "http://localhost:3000/api/settings/reservations";
const ok = (data: unknown): FakeResult => ({ data, error: null });
const DISABLED: FakeResult = {
  data: null,
  error: { code: "P0001", message: "feature_disabled", details: "reservations" },
};

function as(role: string, featureCheck: FakeResult[]) {
  client = fakeSupabase({
    claims: claimsFor(role),
    rpc: {
      feature_check: featureCheck,
      reservation_settings: [ok(RESERVATION_SETTINGS)],
      set_reservation_settings: [ok(SET_RESERVATION_SETTINGS)],
    },
  });
}
const patch = (body: unknown) => settingsRoute.PATCH(jsonRequest(URL_, body, { method: "PATCH" }));

beforeEach(() => reportError.mockClear());

describe("SP5 test 1 (API half): reservations off for a tenant in enforce", () => {
  it("PATCH /api/settings/reservations is a 403 feature_disabled before the procedure is called", async () => {
    as("owner", [DISABLED]);
    const response = await patch({ venuePhone: "+39 000 0000000" });
    expect(response.status).toBe(403);
    const body = (await response.json()) as { error: { code: string; message: string } };
    expect(body.error.code).toBe("feature_disabled");
    expect(body.error.message).toBe("Questa funzione non è attiva per il tuo locale.");
    expect(client.rpc).toHaveBeenCalledWith("feature_check", {
      p_key: "reservations",
      p_entry: "api/settings:patch",
    });
    expect(dataRpcCalls(client)).toHaveLength(0);
  });

  it("another tenant with the feature is unaffected: the same route runs and calls its procedure once", async () => {
    as("owner", [ok("allowed")]);
    const response = await patch({ venuePhone: "+39 000 0000000" });
    expect(response.status).toBe(200);
    expect(dataRpcCalls(client).map((call) => call[0])).toEqual(["set_reservation_settings"]);
  });
});

describe("a request refused for its role never asks for a feature", () => {
  it("a chef on an owner-and-admin route is 403 and feature_check is not called", async () => {
    as("chef", [ok("allowed")]);
    expect((await patch({ venuePhone: "+39 000 0000000" })).status).toBe(403);
    expect(client.rpc).not.toHaveBeenCalledWith("feature_check", expect.anything());
    expect(dataRpcCalls(client)).toHaveLength(0);
  });
});

describe("SP5 test 5 (API half): observe allows, enforce refuses", () => {
  it("observe: an observed answer lets the route run (Postgres logged the one observation row)", async () => {
    as("owner", [ok("observed")]);
    const response = await settingsRoute.GET(new Request(URL_));
    expect(response.status).toBe(200);
    expect(dataRpcCalls(client).map((call) => call[0])).toEqual(["reservation_settings"]);
  });

  it("enforce: the same read is a 403", async () => {
    as("owner", [DISABLED]);
    expect((await settingsRoute.GET(new Request(URL_))).status).toBe(403);
  });

  it("the connector section asks for the connector feature (owner and admin routes only)", async () => {
    client = fakeSupabase({ claims: claimsFor("owner"), rpc: { feature_check: [DISABLED] } });
    expect(
      (await connectorRoute.GET(new Request("http://localhost:3000/api/connector"))).status,
    ).toBe(403);
    expect(client.rpc).toHaveBeenCalledWith("feature_check", {
      p_key: "connector",
      p_entry: "api/connector:get",
    });
  });
});

// Every route that belongs to a module names it (plan §1): a new route in a gated folder without `feature` fails here, so the module cannot be bypassed by
// forgetting the option. The ungated folders are listed too, so a new folder needs a decision.
const MAP: Record<string, string | null> = {
  invoices: "invoices",
  "invoices/[id]/retry": "invoices.extraction",
  costs: "costing",
  "fixed-costs": "costing",
  "cost-centres": "costing",
  "ingredients/[id]/manual-price": "costing",
  "ingredients/[id]/cost-basis": "costing",
  payables: "payables",
  stock: "stock",
  counts: "stock",
  locations: "stock",
  alerts: "alerts",
  rules: "alerts",
  batches: "production",
  "staff-meals": "production",
  trace: "production",
  "menu/[id]/push": "push_forecast",
  menu: "orders",
  tables: "orders",
  "dining-tables": "orders",
  "table-groups": "orders",
  "table-sessions": "orders",
  "order-lines": "orders",
  kitchen: "kitchen",
  sync: "orders",
  "day-close": "day_close",
  "settings/services": "day_close",
  "reports/push-list": "push_forecast",
  "reports/forecast": "push_forecast",
  reports: "reports",
  dashboard: "reports",
  "reservations/[id]/erase-contact": null,
  reservations: "reservations",
  "settings/reservations": "reservations",
  "settings/weight": "weight_sales",
  "settings/coperto": "orders",
  connector: "connector",
  // The owner can always record «off» and revoke a grant, whatever the plan (ungated on purpose, code review of PR 2).
  "connector/switch": null,
  "connector/grants/[id]/revoke": null,
};
const keyFor = (rel: string): string | null | undefined => {
  const prefix = Object.keys(MAP)
    .filter((p) => rel === p || rel.startsWith(`${p}/`))
    .sort((a, b) => b.length - a.length)[0];
  return prefix === undefined ? undefined : MAP[prefix];
};

describe("route options (plan §1)", () => {
  const files = globSync("src/app/api/**/route.ts");
  const rolesRoutes = files
    .map((file) => ({
      file,
      rel: file.replace(/\\/g, "/").replace("src/app/api/", "").replace("/route.ts", ""),
      source: readFileSync(file, "utf8"),
    }))
    .filter((r) => /withApi\(\s*\{[^}]*\broles\b/.test(r.source));

  it("finds the routes", () => {
    expect(rolesRoutes.length).toBeGreaterThan(100);
  });

  it("every roles route in a module folder names that module, in every handler", () => {
    const wrong: string[] = [];
    for (const { rel, source } of rolesRoutes) {
      const key = keyFor(rel);
      if (!key) continue;
      const handlers = (source.match(/withApi\(/g) ?? []).length;
      const named = (
        source.match(new RegExp(`feature:\\s*"${key.replace(".", "\\.")}"`, "g")) ?? []
      ).length;
      if (named !== handlers) wrong.push(`${rel} (${key}): ${named}/${handlers}`);
    }
    expect(wrong).toEqual([]);
  });

  it("an ungated route (core, exports, GDPR erasure, demo purge) names no module", () => {
    const named: string[] = [];
    for (const { rel, source } of rolesRoutes) {
      if (!keyFor(rel) && /\bfeature:\s*"/.test(source)) named.push(rel);
    }
    expect(named).toEqual([]);
  });
});
