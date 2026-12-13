import { describe, expect, it } from "vitest";
import { INGREDIENT_GROUPS, suggestGroup, suggestsDrink } from "@/lib/ingredients/groups";

describe("suggestGroup", () => {
  it.each([
    ["COCA COLA 33 CL", "bevande"],
    ["FANTA LATTINA", "bevande"],
    ["LEMONSODA 33CL", "bevande"],
    ["Acqua naturale 75 cl", "bevande"],
    ["Acqua tonica", "bevande"],
    ["Chianti Classico DOCG", "vino_alcolici"],
    ["Brunello di Montalcino", "vino_alcolici"],
    ["Amaro del Capo", "vino_alcolici"],
    ["Birra Moretti 66cl", "vino_alcolici"],
    ["Manzo muscolo", "carne_pesce"],
    ["Salsiccia di cinghiale", "carne_pesce"],
    ["Pecorino toscano DOP", "latticini"],
    ["Panna da cucina", "latticini"],
    ["Zucchine", "ortofrutta"],
    ["Patate gialle", "ortofrutta"],
    ["Farina 00", "dispensa"],
    ["Olio extravergine", "dispensa"],
    ["Pomodori pelati", "dispensa"],
    ["Aceto di vino rosso", "dispensa"],
    ["Caffè in grani", "dispensa"],
    ["Pasta fresca", "dispensa"],
    ["Soufflé al cioccolato", "dolci"],
    ["Cheesecake", "dolci"],
  ])("%s → %s", (description, group) => {
    expect(suggestGroup(description)).toBe(group);
  });

  it("matches whole words only, ignoring case and accents", () => {
    expect(suggestGroup("PANCETTA")).toBe("carne_pesce");
    expect(suggestGroup("Trasportatore")).toBeNull();
    expect(suggestGroup("SOUFFLE")).toBe("dolci");
  });

  it("returns null when nothing matches or the text is empty", () => {
    expect(suggestGroup("Spese Trasporto (AC)")).toBeNull();
    expect(suggestGroup("")).toBeNull();
    expect(suggestGroup("  --  ")).toBeNull();
  });

  it("only suggests known groups", () => {
    for (const text of ["coca", "vino", "manzo", "latte", "patate", "riso", "torta"]) {
      expect(INGREDIENT_GROUPS).toContain(suggestGroup(text));
    }
  });
});

describe("suggestsDrink", () => {
  it("pre-ticks drinks for bevande and vino e alcolici only", () => {
    expect(suggestsDrink("bevande")).toBe(true);
    expect(suggestsDrink("vino_alcolici")).toBe(true);
    expect(suggestsDrink("dispensa")).toBe(false);
    expect(suggestsDrink(null)).toBe(false);
  });
});
