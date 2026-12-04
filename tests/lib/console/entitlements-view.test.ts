import { describe, expect, it } from "vitest";
import { expiryAfterDay, featureLine, observationLine } from "@/lib/console/entitlements-view";

// SP5 PR 3 (docs/plans/2026-12-03-sp5-entitlements.md §5): the wording of the console's «Funzionalità» section.
const base = {
  key: "stock",
  kind: "module" as const,
  switchable: true,
  inPlan: true,
  override: null,
};

describe("featureLine", () => {
  it("says on or off and in or out of the plan", () => {
    expect(featureLine({ ...base, enabled: true })).toBe("attiva · nel piano");
    expect(featureLine({ ...base, inPlan: false, enabled: false })).toBe(
      "spenta · fuori dal piano",
    );
  });
  it("a feature that cannot be switched is «sempre attiva»", () => {
    expect(featureLine({ ...base, key: "core", switchable: false, enabled: true })).toBe(
      "sempre attiva",
    );
  });
  it("names a live exception, its reason code and the last day it covers", () => {
    expect(
      featureLine({
        ...base,
        enabled: false,
        override: { enabled: false, reasonCode: "unpaid", expiresAt: "2026-12-31T23:00:00.000Z" },
      }),
    ).toBe("spenta · nel piano · eccezione: spenta, motivo unpaid, fino al 31 dic 2026");
    expect(
      featureLine({
        ...base,
        enabled: true,
        override: { enabled: true, reasonCode: "trial", expiresAt: null },
      }),
    ).toBe("attiva · nel piano · eccezione: attiva, motivo trial");
  });
});

describe("observationLine", () => {
  it("is day, key, entry point and count", () => {
    expect(
      observationLine(
        {
          day: "2026-11-15",
          featureKey: "stock",
          entry: "api/stock",
          hits: 3,
          lastAt: "2026-11-15T10:00:00.000Z",
        },
        "2026-11-15",
      ),
    ).toBe("oggi · stock · api/stock · 3 volte");
  });
});

describe("expiryAfterDay", () => {
  it("is the next Rome midnight, in winter (UTC+1) and in summer (UTC+2)", () => {
    expect(expiryAfterDay("2026-12-31")).toBe("2026-12-31T23:00:00.000Z");
    expect(expiryAfterDay("2026-07-14")).toBe("2026-07-14T22:00:00.000Z");
  });
  it("across the clock changes", () => {
    expect(expiryAfterDay("2026-03-28")).toBe("2026-03-28T23:00:00.000Z");
    expect(expiryAfterDay("2026-03-29")).toBe("2026-03-29T22:00:00.000Z");
    expect(expiryAfterDay("2026-10-24")).toBe("2026-10-24T22:00:00.000Z");
    expect(expiryAfterDay("2026-10-25")).toBe("2026-10-25T23:00:00.000Z");
  });
});
