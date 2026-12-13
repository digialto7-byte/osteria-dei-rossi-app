import { describe, expect, it } from "vitest";
import { byGroup, chunkIds, groupLabel, suggestionBatches } from "@/lib/ingredients/group-view";

describe("groupLabel", () => {
  it("names the groups and «Da assegnare»", () => {
    expect(groupLabel(null)).toBe("Da assegnare");
    expect(groupLabel("carne_pesce")).toBe("Carne e pesce");
    expect(groupLabel("vino_alcolici")).toBe("Vino e alcolici");
  });
});

describe("byGroup", () => {
  it("puts «Da assegnare» first, keeps the fixed order and drops empty groups", () => {
    const items = [
      { id: "a", group: "dolci" as const },
      { id: "b", group: null },
      { id: "c", group: "carne_pesce" as const },
      { id: "d", group: "dolci" as const },
    ];
    expect(byGroup(items).map((s) => [s.group, s.items.map((i) => i.id)])).toEqual([
      [null, ["b"]],
      ["carne_pesce", ["c"]],
      ["dolci", ["a", "d"]],
    ]);
  });
});

describe("suggestionBatches", () => {
  const suggestions = [
    { id: "1", group: "bevande" as const, isDrink: true },
    { id: "2", group: "bevande" as const, isDrink: true },
    { id: "3", group: "carne_pesce" as const, isDrink: false },
    { id: "4", group: "vino_alcolici" as const, isDrink: true },
  ];

  it("sends one body per group plus one for the drinks, only for accepted suggestions", () => {
    expect(suggestionBatches(suggestions, new Set(["1", "2", "3"]), new Set(["1", "2"]))).toEqual([
      { ids: ["3"], group: "carne_pesce" },
      { ids: ["1", "2"], group: "bevande" },
      { ids: ["1", "2"], isDrink: true },
    ]);
  });

  it("accepts a group without the drink flag (cooking wine)", () => {
    expect(suggestionBatches(suggestions, new Set(["4"]), new Set())).toEqual([
      { ids: ["4"], group: "vino_alcolici" },
    ]);
  });

  it("never flags a drink whose group suggestion was declined", () => {
    expect(suggestionBatches(suggestions, new Set(["3"]), new Set(["1"]))).toEqual([
      { ids: ["3"], group: "carne_pesce" },
    ]);
  });

  it("sends nothing when nothing is accepted", () => {
    expect(suggestionBatches(suggestions, new Set())).toEqual([]);
  });
});

describe("chunkIds", () => {
  it("splits at 500 by default", () => {
    const ids = Array.from({ length: 1001 }, (_, i) => String(i));
    expect(chunkIds(ids).map((c) => c.length)).toEqual([500, 500, 1]);
    expect(chunkIds([])).toEqual([]);
  });
});
