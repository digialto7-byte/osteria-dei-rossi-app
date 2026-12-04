import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { FEATURE_KEYS, FEATURE_KEY_PATTERN } from "@/lib/entitlements/features";

// SP5 (review of PR 1): FEATURE_KEYS mirrors the catalogue seeded in SQL; this fails when the two drift apart.
const SEED = readFileSync("supabase/migrations/20261209100300_entitlements_catalogue.sql", "utf8");

describe("FEATURE_KEYS", () => {
  it("equals the keys seeded into platform.feature", () => {
    const block = SEED.slice(
      SEED.indexOf("insert into platform.feature"),
      SEED.indexOf("-- legacy-full"),
    );
    const seeded = [...block.matchAll(/^\s+\('([^']+)', '(?:module|metered|release)'/gm)].map(
      (m) => m[1],
    );
    expect(seeded.length).toBeGreaterThan(0);
    expect([...FEATURE_KEYS].sort()).toEqual(seeded.sort());
  });

  it("every key matches the pattern /api/me accepts", () => {
    for (const key of FEATURE_KEYS) expect(key).toMatch(FEATURE_KEY_PATTERN);
    expect("release:new-bill").toMatch(FEATURE_KEY_PATTERN);
    expect("Costing").not.toMatch(FEATURE_KEY_PATTERN);
  });
});
