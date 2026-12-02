import { readdirSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

// Three check constraints are re-created by several milestones. A later milestone that forgets an
// earlier value breaks the procedures of that earlier milestone (the M11/M13 incident). The rule:
// EVERY definition contains every value of every earlier one, in migration order. Checking only the
// last definition is not enough: a database that already holds rows with the dropped value refuses
// the narrower constraint, so the whole deploy stops there (staging, 2026-10-28).
const CONSTRAINTS = [
  "audit_event_entity_type_check",
  "audit_event_action_check",
  "job_run_job_check",
];

// Checks widened on purpose, by name (regex and LIKE patterns, not value lists); pgTAP 360 tests that the old values are still accepted.
const WIDENED_ON_PURPOSE = ["invoice_file_path_ck", "invoice_file_mime_ck"];

const MIGRATIONS = new URL("../../supabase/migrations/", import.meta.url);

type Definition = { file: string; values: string[] };

/** The quoted values of each `constraint <name> check (...)` clause, in migration order. */
function definitionsOf(name: string, files: { file: string; sql: string }[]): Definition[] {
  const out: Definition[] = [];
  const marker = new RegExp(`constraint\\s+${name}\\s+check\\b`, "gi");
  for (const { file, sql } of files) {
    for (const m of sql.matchAll(marker)) {
      const rest = sql.slice(m.index + m[0].length);
      // The clause ends at the next statement end or the next `add constraint`.
      const end = rest.search(/;|add\s+constraint/i);
      const clause = end === -1 ? rest : rest.slice(0, end);
      out.push({ file, values: [...clause.matchAll(/'([^']*)'/g)].map((v) => v[1]!) });
    }
  }
  return out;
}

/** Values of earlier definitions that the last definition lacks. */
function lostValues(defs: Definition[]): string[] {
  if (defs.length < 2) return [];
  const last = new Set(defs[defs.length - 1]!.values);
  return [...new Set(defs.slice(0, -1).flatMap((d) => d.values))]
    .filter((v) => !last.has(v))
    .sort();
}

/** For each definition after the first, the earlier values it lacks (empty entries are left out). */
function narrowings(defs: Definition[]): { file: string; lost: string[] }[] {
  const out: { file: string; lost: string[] }[] = [];
  const seen = new Set<string>();
  for (const def of defs) {
    const own = new Set(def.values);
    const lost = [...seen].filter((v) => !own.has(v)).sort();
    if (lost.length > 0) out.push({ file: def.file, lost });
    def.values.forEach((v) => seen.add(v));
  }
  return out;
}

function readMigrations() {
  return readdirSync(MIGRATIONS)
    .filter((f) => f.endsWith(".sql"))
    .sort()
    .map((file) => ({ file, sql: readFileSync(new URL(file, MIGRATIONS), "utf8") }));
}

describe("check constraints that several milestones re-create", () => {
  const files = readMigrations();

  for (const name of CONSTRAINTS) {
    it(`${name}: the last definition keeps every earlier value`, () => {
      const defs = definitionsOf(name, files);
      expect(defs.length).toBeGreaterThan(0);
      expect(lostValues(defs)).toEqual([]);
    });

    it(`${name}: no definition drops a value of an earlier one`, () => {
      expect(narrowings(definitionsOf(name, files))).toEqual([]);
    });
  }

  it("every other check defined in more than one migration also never drops a value", () => {
    const names = new Set(
      files.flatMap(({ sql }) =>
        [...sql.matchAll(/constraint\s+([a-z0-9_]+)\s+check\b/gi)].map((m) => m[1]!.toLowerCase()),
      ),
    );
    const redefined = [...names].filter((n) => definitionsOf(n, files).length > 1);
    expect(redefined).toEqual(expect.arrayContaining(CONSTRAINTS));
    // The two file checks of invoice are widened on purpose by P2-7 S1 (20261204100000): .xml and .p7m join the three kinds. Their first definition
    // sits inside `create table`, so the scan reads every later quoted string of that statement as a value of it, and a widened regex cannot
    // "contain" the old text. pgTAP 360 proves the three old kinds are still accepted instead.
    const checked = redefined.filter((n) => !WIDENED_ON_PURPOSE.includes(n));
    const narrowed = checked
      .map((n) => ({ name: n, narrowings: narrowings(definitionsOf(n, files)) }))
      .filter((r) => r.narrowings.length > 0);
    expect(narrowed).toEqual([]);
  });

  it("the last audit definitions carry the reservations settings values (reservations plan A2)", () => {
    const entity = definitionsOf("audit_event_entity_type_check", files).at(-1)!;
    const action = definitionsOf("audit_event_action_check", files).at(-1)!;
    expect(entity.values).toContain("reservation_settings");
    expect(action.values).toContain("reservation_settings.changed");
    // re-pinned on purpose by the MCP connector (PR 1, step 4; was 20261206210200_stock_opening_tables.sql): entity type connector_grant
    // on purpose by opening stock (step 5; was 20261124100200_reservation_settings.sql)
    // re-pinned on purpose by the MCP connector (PR 3b; was 20261208101400_connector_grant.sql): entity type reservation, reservation.created_by_connector
    expect(entity.file).toBe("20261208102000_connector_booking.sql");
    expect(entity.values).toContain("reservation");
    expect(action.values).toContain("reservation.created_by_connector");
    expect(entity.values).toContain("connector_grant");
    expect(action.values).toEqual(
      expect.arrayContaining([
        "tenant.connector_enabled",
        "tenant.connector_disabled",
        "connector_grant.created",
        "connector_grant.revoked",
      ]),
    );
  });

  it("the last job_run definition carries the reservations jobs (reservations plan B3 and B4)", () => {
    const job = definitionsOf("job_run_job_check", files).at(-1)!;
    expect(job.values).toContain("reservation-mail");
    expect(job.values).toContain("reservation-retention");
    expect(job.values).toContain("kpi-rollup");
    // P2-1 A4b (wrong-code retention, founder decision Q-T2 = V2) appends mfa-failure-retention in 20261201100500 and keeps every earlier job.
    expect(job.values).toContain("mfa-failure-retention");
    // Web push (ADR-051) appends web-push in 20261209100000 and keeps every earlier job (re-pinned on purpose by web push; was 20261201100500 as the last one).
    expect(job.values).toContain("web-push");
    expect(job.file).toBe("20261209100000_web_push.sql");
    const defs = definitionsOf("job_run_job_check", files);
    expect(defs.at(-2)!.file).toBe("20261201100500_mfa_failure_retention.sql");
    expect(job.values).toEqual(expect.arrayContaining(defs.at(-2)!.values));
    // the mail migration added reservation-mail before them, and the reservation retention one kept it (and P2-1 kept both)
    expect(defs.at(-3)!.file).toBe("20261128100300_reservation_retention.sql");
    expect(defs.at(-3)!.values).toContain("reservation-mail");
    expect(defs.at(-4)!.file).toBe("20261128100200_reservation_mail.sql");
    expect(defs.at(-4)!.values).toContain("reservation-mail");
  });

  it("finds the definitions in more than one migration for the audit checks", () => {
    expect(definitionsOf("audit_event_action_check", files).length).toBeGreaterThan(3);
    expect(definitionsOf("job_run_job_check", files).length).toBeGreaterThan(2);
  });

  it("fails on a synthetic list that drops a value", () => {
    const synthetic = [
      {
        file: "a.sql",
        sql: "alter table t add constraint c_check check (x in ('one', 'two', 'three'));",
      },
      {
        file: "b.sql",
        sql: "alter table t\n  drop constraint c_check,\n  add constraint c_check check (x in ('one', 'three', 'four'));",
      },
    ];
    expect(lostValues(definitionsOf("c_check", synthetic))).toEqual(["two"]);
  });

  it("flags a middle definition that drops a value even when a later one restores it", () => {
    const synthetic = [
      { file: "a.sql", sql: "add constraint c_check check (x in ('one', 'two'));" },
      {
        file: "b.sql",
        sql: "drop constraint c_check, add constraint c_check check (x in ('one'));",
      },
      { file: "c.sql", sql: "add constraint c_check check (x in ('one', 'two', 'three'));" },
    ];
    const defs = definitionsOf("c_check", synthetic);
    expect(lostValues(defs)).toEqual([]);
    expect(narrowings(defs)).toEqual([{ file: "b.sql", lost: ["two"] }]);
  });

  it("reads a named check inside create table as a definition", () => {
    const synthetic = [
      { file: "a.sql", sql: "create table t (x text, constraint c_check check (x in ('one')));" },
    ];
    expect(definitionsOf("c_check", synthetic)).toEqual([{ file: "a.sql", values: ["one"] }]);
  });

  it("passes on a synthetic list that only adds values", () => {
    const synthetic = [
      { file: "a.sql", sql: "add constraint c_check check (x in ('one'));" },
      { file: "b.sql", sql: "add constraint c_check check (x in ('one', 'two'));" },
    ];
    expect(lostValues(definitionsOf("c_check", synthetic))).toEqual([]);
  });
});
