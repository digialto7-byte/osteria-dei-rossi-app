import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

// MCP connector guards (docs/plans/2026-11-29-mcp-connector.md §9, ADR-050). Created by PR 1 (steps 3 and 4); every later MCP migration step adds
// its file and its objects to STEPS on purpose. The rules are SP3's (sp3-preserves): each file creates or replaces only the objects listed for it;
// none re-creates a gate helper, the PIN login or the access-token hook (PR 2's step 6 lists the hook on purpose), cascades, deletes, truncates, or
// names an object for cost, margin, price or service; every new public function is on pgTAP 327's exclusion list with its comment and is pinned by
// an MCP pgTAP file (448–453) for its definer, search_path and grants.
const MIGRATIONS = join(process.cwd(), "supabase/migrations");
const PGTAP_DIR = join(process.cwd(), "supabase/tests/database");
/** The first MCP migration: the connector's files are this one and every later 20261208* file (SP3 ends at 20261208101200). */
const FIRST = "20261208101300";

type Step = {
  file: string;
  tables: string[];
  functions: string[];
  triggers: string[];
  /** Gate helpers or the hook a step re-creates on purpose (lead V5 2026-11-29, ADR-050 addendum). Default: none. */
  redefines?: string[];
  /** The only tables a step may delete from, in order (step 8 re-creates the auth purge with one more delete). Default: none. */
  deletesFrom?: string[];
};
const STEPS: Step[] = [
  {
    // Step 3: the venue's switch.
    file: "20261208101300_connector_switch.sql",
    tables: ["public.tenant_connector_event"],
    functions: ["app.connector_enabled", "public.set_connector_enabled"],
    triggers: ["tenant_connector_event_append_only", "tenant_connector_event_no_truncate"],
  },
  {
    // Step 4: the consent grant.
    file: "20261208101400_connector_grant.sql",
    tables: ["public.connector_grant"],
    functions: [
      "app.connector_roles",
      "app.connector_grant_days",
      "app.connector_grant_hourly_cap",
      "app.connector_grant_guard",
      "public.connector_grant",
      "public.connector_revoke",
      "public.connector_grants",
      "public.connector_state",
      // Review of PR 1 (finding 1): the demo reset's list gains the two connector tables (re-created from 20261206220000).
      "app.demo_purge_tables",
    ],
    triggers: ["connector_grant_guard", "connector_grant_no_delete", "connector_grant_no_truncate"],
  },
  {
    // Step 6: the hook's connector branch (lead L7: before the PIN branch, whose text is unchanged; sp3-hook-branches pins it).
    file: "20261208101500_hook_connector_branch.sql",
    tables: [],
    functions: ["app.custom_access_token_hook"],
    triggers: [],
    redefines: ["app.custom_access_token_hook"],
  },
  {
    // Step 7: the guards. The three gate helpers gain `and not app.is_connector()` (lead V5: a connector token has no tenant and no role anywhere).
    file: "20261208101600_connector_guards.sql",
    tables: [],
    functions: [
      "app.is_connector",
      "app.tenant_id",
      "app.role",
      "app.app_user_id",
      "app.membership_ungated",
      "app.connector_grant_live",
      "app.connector_paths",
      "app.connector_write_paths",
      "connector_guard.pre_request",
    ],
    triggers: [],
    redefines: ["app.tenant_id", "app.role", "app.app_user_id"],
  },
  {
    // Step 8: the call log, connector_call_begin, connector_calls and the auth purge with one more delete (13 months, F5).
    file: "20261208101700_connector_call.sql",
    tables: ["app.connector_call"],
    functions: [
      "app.connector_tools",
      "app.connector_limits",
      "app.connector_call_guard",
      "public.connector_call_begin",
      "public.connector_calls",
      "app.purge_auth_data",
    ],
    triggers: ["connector_call_append_only", "connector_call_no_truncate"],
    deletesFrom: [
      "public.auth_attempt",
      "public.staff_session",
      "public.device_enrolment",
      "app.enrol_failure",
      "app.session_tenant",
      "platform.console_session",
      "app.connector_call",
    ],
  },
  {
    // Step 10a (PR 3a): the tool reads under a per-call context (lead V5, option B). The gate helpers gain the context as a second source, for a connector
    // token inside connector_read only; connector_read deletes its own context rows older than one day.
    file: "20261208101800_connector_reads.sql",
    tables: ["app.connector_context"],
    functions: [
      "app.connector_ctx",
      "app.tenant_id",
      "app.role",
      "app.app_user_id",
      "app.connector_write_paths",
      "app.connector_args",
      "app.connector_dispatch",
      "public.connector_read",
    ],
    triggers: [],
    redefines: ["app.tenant_id", "app.role", "app.app_user_id"],
    deletesFrom: ["app.connector_context"],
  },
  {
    // Step 10b (PR 3a): decision a (the factor-removal trigger) and decision b (seven definers refuse a connector token first, text otherwise unchanged).
    file: "20261208101900_connector_refusals.sql",
    tables: [],
    functions: [
      "app.connector_factor_removed",
      "public.my_memberships",
      "public.select_tenant",
      "public.select_console",
      "public.platform_mfa_attempt_allowed",
      "public.platform_mfa_record_failure",
      "public.platform_mfa_record_enrolled",
      "public.platform_mfa_enrol_check",
    ],
    triggers: ["connector_factor_removed"],
    // select_tenant and select_console keep their own deletes (console mode and the chosen venue of the session), text unchanged.
    deletesFrom: ["platform.console_session", "app.session_tenant"],
  },
  {
    // Step 10c (PR 3b): the booking tool (plan §13): the source 'claude', the audit codes, the staff procedure with a source (the five-argument form now calls
    // it), the used-confirmation table, the Vault key's helpers, prepare and commit, the consent page's venue list, and prepare joins the writable paths.
    // The commit deletes its own used confirmations older than one day (bounded, as connector_read purges its context rows).
    file: "20261208102000_connector_booking.sql",
    tables: ["app.connector_booking_nonce"],
    functions: [
      "app.create_staff_reservation_at",
      "app.create_staff_reservation_at",
      "app.connector_booking_mac",
      "app.connector_booking_body",
      "app.connector_booking_code",
      "public.connector_booking_prepare",
      "public.connector_booking_commit",
      "public.connector_eligible_tenants",
      "app.connector_write_paths",
    ],
    triggers: [],
    deletesFrom: ["app.connector_booking_nonce"],
  },
  {
    // Step 14 (plan §14, lead OK 2026-12-01): the catalogue write tools. Prepare and commit run the existing procedures under connector_read's per-call
    // context, the pending table keeps the prepared bodies (short tokens), app.create_ingredient is POST /api/ingredients as one procedure, and the
    // dispatch gains the read ricette. Both purge their own old rows (as the booking commit); the context helper purges old context rows (as connector_read).
    file: "20261208102300_connector_catalogue_write.sql",
    tables: ["app.connector_write_pending"],
    functions: [
      "app.connector_write_tools",
      "app.connector_tools",
      "app.connector_write_paths",
      "app.connector_hidden_text",
      "app.connector_write_body",
      "app.create_ingredient",
      "app.connector_recipe_view",
      "app.connector_ricette",
      "app.connector_dispatch",
      "app.connector_write_apply",
      "app.connector_write_code",
      "app.connector_write_context",
      "public.connector_write_prepare",
      "public.connector_write_commit",
    ],
    triggers: [],
    deletesFrom: [
      "app.connector_context",
      "app.connector_write_pending",
      "app.connector_write_pending",
    ],
  },
];

const FORBIDDEN_DEFINITIONS = [
  "app.tenant_id",
  "app.role",
  "app.app_user_id",
  "app.mfa_needs_aal2",
  "app.staff_session_open",
  "app.pin_sign_in_allowed",
  "app.custom_access_token_hook",
  "public.pin_login_begin",
  "public.pin_login_finish",
  "public.mfa_reset_service_begin",
];

/** Later migrations that are not connector steps (re-pinned on purpose by the manual ingredient price). */
const NOT_MCP = [
  "20261208102100_cost_basis_manual_enum.sql",
  "20261208102200_manual_ingredient_price.sql",
  // Re-pinned on purpose by the reservations board: a waiter-readable table list, not a connector step.
  "20261208102400_reservation_board.sql",
  // re-pinned on purpose by invoice fixed costs (December 2026): not a connector step
  "20261209100100_invoice_fixed_cost.sql",
];

/** The connector's migration files, sorted. */
function mcpMigrations(dir: string): string[] {
  return readdirSync(dir)
    .filter((f) => f.startsWith("20261208") && f.endsWith(".sql") && f >= FIRST)
    .sort();
}

/** The SQL without its `--` comments, so a name mentioned in a comment is not a definition. */
function sqlWithoutComments(sql: string): string {
  return sql
    .split("\n")
    .map((l) => l.replace(/--.*$/, ""))
    .join("\n");
}

/** Names after `create [or replace] <kind>`, lower-cased (qualified for tables and functions, bare for triggers). */
function created(sql: string, kind: "table" | "function" | "trigger"): string[] {
  const re = {
    table:
      /create\s+(?:unlogged\s+|temp(?:orary)?\s+)?table\s+(?:if\s+not\s+exists\s+)?([a-z_]+\.[a-z_0-9]+)/gi,
    function: /create\s+(?:or\s+replace\s+)?function\s+([a-z_]+\.[a-z_0-9]+)/gi,
    trigger: /create\s+(?:or\s+replace\s+)?trigger\s+([a-z_0-9]+)/gi,
  }[kind];
  return [...sql.matchAll(re)].map((m) => m[1]!.toLowerCase());
}

const readSql = (file: string) => sqlWithoutComments(readFileSync(join(MIGRATIONS, file), "utf8"));

type PgtapFile = { file: string; text: string };

/** Problems with the pin of one new public function; empty when 327 lists it with its comment and an MCP pgTAP file pins its properties. */
function exclusionProblems(name: string, text327: string, files: PgtapFile[]): string[] {
  const problems: string[] = [];
  const line = text327.split("\n").find((l) => l.includes(`'${name}'`));
  if (line === undefined) problems.push(`${name}: not in 327's exclusion list`);
  else if (
    !/MCP connector step \d+/.test(line) ||
    !/re-pinned on purpose by the MCP connector/.test(line)
  )
    problems.push(
      `${name}: its 327 line lacks "MCP connector step <n>" or "re-pinned on purpose by the MCP connector"`,
    );
  const pinning = files.filter(
    (f) =>
      f.text.includes(name) &&
      /prosecdef/.test(f.text) &&
      /search_path/.test(f.text) &&
      /has_function_privilege/.test(f.text),
  );
  if (pinning.length === 0)
    problems.push(
      `${name}: no MCP pgTAP file mentions it with prosecdef, search_path and has_function_privilege`,
    );
  return problems;
}

describe("MCP connector migrations", () => {
  it("are exactly the steps built so far, after SP3's last file", () => {
    expect(mcpMigrations(MIGRATIONS).filter((f) => !NOT_MCP.includes(f))).toEqual(
      STEPS.map((s) => s.file),
    );
    for (const step of STEPS)
      expect(step.file.localeCompare("20261208101200_console_session_purge.sql")).toBeGreaterThan(
        0,
      );
  });

  it("self-test: the listing sees a later file and ignores SP3's", () => {
    const dir = mkdtempSync(join(tmpdir(), "mcp-"));
    try {
      writeFileSync(join(dir, "20261208101200_console_session_purge.sql"), "");
      writeFileSync(join(dir, STEPS[0]!.file), "");
      writeFileSync(join(dir, "20261208999999_extra.sql"), "");
      expect(mcpMigrations(dir)).toEqual([STEPS[0]!.file, "20261208999999_extra.sql"]);
    } finally {
      rmSync(dir, { recursive: true });
    }
  });

  for (const step of STEPS) {
    describe(step.file, () => {
      it("creates and replaces only the tables, functions and triggers listed for it", () => {
        const sql = readSql(step.file);
        expect(created(sql, "table")).toEqual(step.tables);
        expect(created(sql, "function")).toEqual(step.functions);
        expect(created(sql, "trigger")).toEqual(step.triggers);
      });

      it("never re-creates the gate helpers, the PIN login or the hook", () => {
        const defined = created(readSql(step.file), "function");
        for (const name of FORBIDDEN_DEFINITIONS.filter((n) => !(step.redefines ?? []).includes(n)))
          expect(defined).not.toContain(name);
        for (const name of step.redefines ?? []) expect(FORBIDDEN_DEFINITIONS).toContain(name);
      });

      it("never cascades or truncates, and deletes only from the tables listed for it", () => {
        const sql = readSql(step.file);
        expect(sql).not.toMatch(/\bdrop\b[^;]*\bcascade\b/i);
        expect(sql).not.toMatch(/^\s*truncate\s/im);
        const targets = [...sql.matchAll(/^\s*delete\s+from\s+([a-z_]+\.[a-z_0-9]+)/gim)].map((m) =>
          m[1]!.toLowerCase(),
        );
        expect(targets).toEqual(step.deletesFrom ?? []);
        expect([...sql.matchAll(/^\s*delete\s+from\b/gim)].length).toBe(
          (step.deletesFrom ?? []).length,
        );
      });

      it("names no object for cost, margin, price or service (naming rule, pgTAP 286)", () => {
        const sql = readSql(step.file);
        for (const name of [
          ...created(sql, "table"),
          ...created(sql, "function"),
          ...created(sql, "trigger"),
        ])
          expect(name).not.toMatch(/cost|margin|price|service/);
      });

      it("keeps the extraction model ID out of SQL", () => {
        expect(readFileSync(join(MIGRATIONS, step.file), "utf8")).not.toMatch(/claude-[a-z]/i);
      });
    });
  }
});

describe("MCP connector: pgTAP 327's exclusion list", () => {
  const text327 = readFileSync(join(PGTAP_DIR, "327_p20b_preserves.test.sql"), "utf8");
  const mcpFiles: PgtapFile[] = readdirSync(PGTAP_DIR)
    .filter((f) => /^4(4[89]|5[0-8])_mcp_.*\.test\.sql$/.test(f))
    .map((file) => ({ file, text: readFileSync(join(PGTAP_DIR, file), "utf8") }));
  const publicFunctions = STEPS.flatMap((step) => step.functions)
    .filter((fn) => fn.startsWith("public."))
    .map((fn) => fn.slice("public.".length));

  it("sees the MCP pgTAP files and at least one public function", () => {
    expect(mcpFiles.map((f) => f.file)).toEqual([
      "448_mcp_switch.test.sql",
      "449_mcp_grant.test.sql",
      "450_mcp_hook_connector.test.sql",
      "451_mcp_pre_request.test.sql",
      "452_mcp_guards.test.sql",
      "453_mcp_call_begin.test.sql",
      "454_mcp_connector_read.test.sql",
      "455_mcp_refusals.test.sql",
      "456_mcp_booking.test.sql",
      "458_mcp_catalogue_write.test.sql",
    ]);
    expect(publicFunctions.length).toBeGreaterThan(0);
  });

  for (const name of publicFunctions) {
    it(`${name} is excluded in 327 with its comment and pinned by an MCP pgTAP file`, () => {
      expect(exclusionProblems(name, text327, mcpFiles)).toEqual([]);
    });
  }

  it("self-test: a name missing from 327, one without its comment and one with no pinning file are each reported", () => {
    const good: PgtapFile = {
      file: "450_mcp_x.test.sql",
      text: "connector_x prosecdef search_path has_function_privilege",
    };
    const listed =
      "  'connector_x' /* MCP connector step 7: re-pinned on purpose by the MCP connector */\n";
    expect(exclusionProblems("connector_x", listed, [good])).toEqual([]);
    expect(exclusionProblems("connector_x", "  'other'\n", [good])).toHaveLength(1);
    expect(
      exclusionProblems("connector_x", "  'connector_x' /* MCP connector step 7 */\n", [good]),
    ).toHaveLength(1);
    expect(exclusionProblems("connector_x", listed, [])).toHaveLength(1);
    for (const lacking of ["prosecdef", "search_path", "has_function_privilege"])
      expect(
        exclusionProblems("connector_x", listed, [
          { file: "f", text: good.text.replace(lacking, "") },
        ]),
      ).toHaveLength(1);
  });
});
