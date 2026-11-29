import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

// MCP connector PR 2 (ADR-050 addendum "L2 revised", lead V5 2026-11-29): an OAuth access token of a user with a second factor can still write the user's
// Supabase user_metadata (local run of the PR 0 spike), so nothing in the app may ever read it: no file under src/ and no migration names it.
const ROOT = process.cwd();
const PATTERN = /user_metadata|raw_user_meta_data|userMetadata/;

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? files(path) : [path];
  });
}

describe("nothing reads Supabase user_metadata", () => {
  const scanned = [...files(join(ROOT, "src")), ...files(join(ROOT, "supabase/migrations"))].filter(
    (f) => /\.(ts|tsx|js|mjs|sql)$/.test(f),
  );

  it("the scan sees the sources and the migrations", () => {
    expect(scanned.some((f) => f.endsWith(".sql"))).toBe(true);
    expect(scanned.some((f) => f.endsWith(".ts"))).toBe(true);
  });

  it("no file under src/ or supabase/migrations reads it", () => {
    expect(
      scanned
        .filter((f) => PATTERN.test(readFileSync(f, "utf8")))
        .map((f) => f.slice(ROOT.length + 1)),
    ).toEqual([]);
  });

  it("self-test: the pattern sees each spelling", () => {
    for (const text of ["claims.user_metadata", "u.raw_user_meta_data", "user.userMetadata"])
      expect(PATTERN.test(text)).toBe(true);
    expect(PATTERN.test("app_metadata")).toBe(false);
  });
});
