// Keeps the print setting ranges (src/lib/printing/settings.ts) in step with the SQL of label printing PR 1 (20261214100000_print_settings.sql):
// the CHECKs and defaults on public.tenant and the ranges public.set_tenant_settings validates.
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  LABEL_LENGTH_DEFAULT_MM,
  LABEL_LENGTH_MAX_MM,
  LABEL_LENGTH_MIN_MM,
  PRINT_SCALE_DEFAULT_PCT,
  PRINT_SCALE_MAX_PCT,
  PRINT_SCALE_MIN_PCT,
} from "@/lib/printing/settings";

const sql = readFileSync(
  new URL("../../supabase/migrations/20261214100000_print_settings.sql", import.meta.url),
  "utf8",
);
const num = (pattern: RegExp) => {
  const m = pattern.exec(sql);
  if (!m) throw new Error(`not found: ${pattern}`);
  return m.slice(1).map(Number);
};

describe("print settings match the migration", () => {
  it("label length: default and CHECK", () => {
    expect(num(/label_length_mm smallint not null default (\d+)/)).toEqual([
      LABEL_LENGTH_DEFAULT_MM,
    ]);
    expect(num(/check \(label_length_mm between (\d+) and (\d+)\)/)).toEqual([
      LABEL_LENGTH_MIN_MM,
      LABEL_LENGTH_MAX_MM,
    ]);
  });

  it("print scale: default and CHECK", () => {
    expect(num(/print_scale_pct smallint not null default (\d+)/)).toEqual([
      PRINT_SCALE_DEFAULT_PCT,
    ]);
    expect(num(/check \(print_scale_pct between (\d+) and (\d+)\)/)).toEqual([
      PRINT_SCALE_MIN_PCT,
      PRINT_SCALE_MAX_PCT,
    ]);
  });

  it("set_tenant_settings validates the same ranges", () => {
    expect(num(/'labelLengthMm'\)::numeric not between (\d+) and (\d+)/)).toEqual([
      LABEL_LENGTH_MIN_MM,
      LABEL_LENGTH_MAX_MM,
    ]);
    expect(num(/'printScalePct'\)::numeric not between (\d+) and (\d+)/)).toEqual([
      PRINT_SCALE_MIN_PCT,
      PRINT_SCALE_MAX_PCT,
    ]);
  });

  it("the comanda switch is off by default", () => {
    expect(sql).toMatch(/add column comanda_print boolean not null default false/);
  });
});
