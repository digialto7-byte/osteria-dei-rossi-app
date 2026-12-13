import { describe, expect, it } from "vitest";
import { MERGE_BLOCKERS, blockerMessage } from "@/lib/ingredients/merge-blockers";
import { canMerge, mergedLabel, mergeTargets, previewLines } from "@/lib/ingredients/merge-view";
import { it as itMessages } from "@/lib/i18n/messages/it";
import { en as enMessages } from "@/lib/i18n/messages/en";
import type { MergePreview } from "@/server/master/merge-ingredients";

const ing = (
  id: string,
  name: string,
  over: Partial<{
    baseUnit: "kg" | "l" | "pz";
    isDrink: boolean;
    isActive: boolean;
    mergedIntoId: string | null;
  }> = {},
) => ({
  id,
  name,
  baseUnit: "kg" as const,
  isDrink: false,
  isActive: true,
  mergedIntoId: null,
  ...over,
});

const SOURCE = ing("s", "Parmigiano");
const ALL = [
  SOURCE,
  ing("b", "Grana"),
  ing("a", "Parmigiano Reggiano"),
  ing("l", "Latte", { baseUnit: "l" }),
  ing("d", "Caramelle", { isDrink: true }),
  ing("x", "Vecchio", { isActive: false }),
  ing("m", "Unito", { isActive: false, mergedIntoId: "a" }),
];

const PREVIEW: MergePreview = {
  source: { id: "s", name: "Parmigiano", baseUnit: "kg" },
  target: { id: "a", name: "Parmigiano Reggiano", baseUnit: "kg" },
  supplierItems: 3,
  invoiceLines: 1,
  recipes: [
    { key: "k1", name: "Sugo", version: 2, isActive: true, combined: false },
    { key: "k2", name: "Crema", version: 1, isActive: true, combined: true },
    { key: "k3", name: "Fonduta", version: 4, isActive: false, combined: false },
  ],
  stockByLocation: [],
  staffMealRule: "moved",
  allergensAdded: ["uova"],
  groupCopied: "latticini",
  blockers: [],
  warnings: [
    { code: "allergens_added", allergens: ["uova"] },
    { code: "group_copied", group: "latticini" },
    { code: "stock_flag_differs" },
  ],
};

describe("merge view", () => {
  it("offers «Unisci con…» on an active, never-merged ingredient to someone who edits master data", () => {
    expect(canMerge(SOURCE, true)).toBe(true);
    expect(canMerge(SOURCE, false)).toBe(false);
    expect(canMerge(ing("x", "X", { isActive: false }), true)).toBe(false);
    expect(canMerge(ing("m", "M", { isActive: false, mergedIntoId: "a" }), true)).toBe(false);
  });

  it("targets: active, never merged, not the source, same base unit and drink flag, by name", () => {
    expect(mergeTargets(ALL, SOURCE).map((i) => i.id)).toEqual(["b", "a"]);
  });

  it("names the target of a retired ingredient", () => {
    expect(mergedLabel(ALL[6]!, ALL)).toBe("unito a Parmigiano Reggiano");
    expect(mergedLabel(ing("m", "M", { isActive: false, mergedIntoId: "zz" }), ALL)).toBe(
      "unito a un altro ingrediente",
    );
    expect(mergedLabel(SOURCE, ALL)).toBeNull();
  });

  it("turns the preview into sentences and allows the confirm without blockers", () => {
    const lines = previewLines(PREVIEW);
    expect(lines.changes).toEqual([
      "Articoli dei fornitori spostati: 3",
      "Righe di fatture in revisione spostate: 1",
      "Ricette con una nuova versione: 3",
      "Crema: le due righe diventano una sola",
      "Fonduta (disattivata)",
      "La regola dei pasti del personale passa a «Parmigiano Reggiano».",
    ]);
    expect(lines.warnings).toHaveLength(3);
    expect(lines.warnings[0]).toContain("Uova");
    expect(lines.warnings[1]).toContain("«Parmigiano Reggiano» prende il gruppo");
    expect(lines.blockers).toEqual([]);
    expect(lines.canConfirm).toBe(true);
  });

  it("lists the blockers and the stock per location, and then refuses the confirm", () => {
    const lines = previewLines({
      ...PREVIEW,
      warnings: [],
      stockByLocation: [{ locationId: "l1", location: "Cucina", qty: 2.5 }],
      blockers: [
        { code: "merge_source_has_stock" },
        { code: "merge_recipe_invalid", recipes: ["Sugo"] },
      ],
    });
    expect(lines.stock).toEqual(["Cucina: 2,5 kg"]);
    expect(lines.blockers[1]).toMatch(/Sugo$/);
    expect(lines.canConfirm).toBe(false);
  });

  it("every blocker has an Italian and an English sentence", () => {
    for (const code of [...MERGE_BLOCKERS, "merge_same_ingredient"]) {
      const key = `merge.blocker.${code}`;
      expect(itMessages).toHaveProperty([key]);
      expect(enMessages).toHaveProperty([key]);
    }
    expect(blockerMessage({ code: "merge_open_count" })).toContain("conteggio aperto");
  });
});
