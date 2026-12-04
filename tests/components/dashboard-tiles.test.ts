import { readFileSync } from "node:fs";
import { createElement, type ReactElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { DashboardTiles } from "@/components/dashboard/dashboard-tiles";
import { TileDefaultOpen } from "@/components/dashboard/tile";
import { ComingSoonTile } from "@/components/dashboard/coming-soon-tile";
import { FixedCostsTile } from "@/components/dashboard/fixed-costs-tile";
import { FoodCostTile } from "@/components/dashboard/food-cost-tile";
import { PayablesTile } from "@/components/dashboard/payables-tile";
import { PlatesTile } from "@/components/dashboard/plates-tile";
import { PriceVarianceTile } from "@/components/dashboard/price-variance-tile";
import { PushListTile } from "@/components/dashboard/push-list-tile";
import { StockRiskTile } from "@/components/dashboard/stock-risk-tile";
import { TodayListsTile } from "@/components/dashboard/today-lists-tile";
import { WasteTile } from "@/components/dashboard/waste-tile";
import { YesterdayTile } from "@/components/dashboard/yesterday-tile";
import { dueWords } from "@/lib/dashboard/dashboard-view";
import type { OwnerDashboard } from "@/server/dashboard/output";
import { renderDashboard } from "@/server/dashboard/render";
import { dashboardSqlSchema } from "@/server/dashboard/sql-schema";
import { adminSql, ownerSql, purchaseDueAlert } from "../fixtures/dashboard-sql";

type Tiles = OwnerDashboard["tiles"];
const fresh = (): Tiles => {
  const out = renderDashboard(dashboardSqlSchema.parse(ownerSql()), "it", "Europe/Rome");
  if (out.role !== "owner") throw new Error("owner expected");
  return out.tiles;
};
// M25b: the tiles are collapsed by default (headline, link, "Dettagli"). These tests are about the content of the bodies, so they render
// the tile open through the provider that exists for that. The collapsed state is tested below and in tile-disclosure.test.ts.
const html = (element: ReactElement) =>
  renderToStaticMarkup(createElement(TileDefaultOpen.Provider, { value: true }, element));
const collapsedHtml = (element: ReactElement) => renderToStaticMarkup(element);
const linksTo = (markup: string, href: string) =>
  [...markup.matchAll(/<a [^>]*href="([^"]*)"[^>]*>/g)].filter((m) => m[1] === href).length;

describe("every tile", () => {
  const cases: Array<[string, (t: Tiles) => ReactElement, string]> = [
    ["pushList", (t) => createElement(PushListTile, { tile: t.pushList }), "/spingere"],
    ["yesterday", (t) => createElement(YesterdayTile, { tile: t.yesterday }), "/report"],
    ["todayLists", (t) => createElement(TodayListsTile, { tile: t.todayLists }), "/avvisi"],
    ["plates", (t) => createElement(PlatesTile, { tile: t.plates }), "/costi"],
    ["foodCost", (t) => createElement(FoodCostTile, { tile: t.foodCost }), "/costi"],
    ["payables", (t) => createElement(PayablesTile, { tile: t.payables }), "/pagamenti"],
    ["stockAtRisk", (t) => createElement(StockRiskTile, { tile: t.stockAtRisk }), "/magazzino"],
    ["waste", (t) => createElement(WasteTile, { tile: t.waste }), "/magazzino/sprechi"],
    [
      "priceVariance",
      (t) => createElement(PriceVarianceTile, { tile: t.priceVariance }),
      "/avvisi",
    ],
    [
      "fixedCosts",
      (t) => createElement(FixedCostsTile, { tile: t.fixedCosts }),
      "/costi/impostazioni",
    ],
  ];

  it.each(cases)(
    "%s: a labelled section with data-tile and exactly one detail link",
    (key, make, href) => {
      const markup = html(make(fresh()));
      const section = /<section([^>]*)>/.exec(markup)?.[1] ?? "";
      expect(section).toContain(`data-tile="${key}"`);
      const labelledBy = /aria-labelledby="([^"]+)"/.exec(section)?.[1];
      expect(labelledBy).toBeTruthy();
      expect(markup).toMatch(new RegExp(`<h2[^>]*id="${labelledBy}"`));
      expect(linksTo(markup, href)).toBe(1);
      const link = [...markup.matchAll(/<a [^>]*>/g)]
        .map((m) => m[0])
        .find((a) => a.includes(`href="${href}"`));
      expect(link).toContain("min-h-tap");
    },
  );

  it.each(cases)("%s: uses tokens only (no inline style, hex or palette colour)", (_key, make) => {
    const markup = html(make(fresh()));
    expect(markup).not.toMatch(
      /\sstyle=|#[0-9a-f]{3,8}\b|(?:bg|text|border)-(?:red|green|gray|blue|amber)-\d/i,
    );
  });
});

describe("empty states (plan 3.4)", () => {
  it("todayLists", () => {
    const t = fresh();
    Object.assign(t.todayLists, { prep: [], purchase: [], prepCount: 0, purchaseCount: 0 });
    expect(html(createElement(TodayListsTile, { tile: t.todayLists }))).toContain(
      "Niente da preparare o da ordinare oggi.",
    );
  });

  it("plates: no plate at all, with the link to create a recipe", () => {
    const t = fresh();
    Object.assign(t.plates, { worst: [], incomplete: [], incompleteCount: 0 });
    const markup = html(createElement(PlatesTile, { tile: t.plates }));
    expect(markup).toContain("Nessun piatto attivo.");
    expect(linksTo(markup, "/ricette/nuova")).toBe(1);
  });

  it("plates: none complete; the incomplete list stays", () => {
    const t = fresh();
    t.plates.worst = [];
    const markup = html(createElement(PlatesTile, { tile: t.plates }));
    expect(markup).toContain("Nessun piatto con costo completo.");
    expect(markup).toContain("Ossobuco (fixture)");
    expect(markup).not.toContain("Nessun piatto attivo.");
  });

  it("foodCost", () => {
    const t = fresh();
    Object.assign(t.foodCost, { overallPct: null, platesCounted: 0, platesIncomplete: 2 });
    const markup = html(createElement(FoodCostTile, { tile: t.foodCost }));
    expect(markup).toContain("Nessun piatto con costo completo.");
    expect(markup).not.toMatch(/\d+,\d\d\s+%/);
  });

  it("payables", () => {
    const t = fresh();
    Object.assign(t.payables, {
      overdue: { count: 0, amountEur: 0 },
      dueSoon: { count: 0, amountEur: 0 },
      items: [],
    });
    expect(html(createElement(PayablesTile, { tile: t.payables }))).toContain(
      "Nessun pagamento scaduto o in scadenza nei prossimi 7 giorni.",
    );
  });

  it("stockAtRisk", () => {
    const t = fresh();
    t.stockAtRisk.belowMin = { count: 0, items: [] };
    t.stockAtRisk.expiringLots = { count: 0, items: [] };
    t.stockAtRisk.expiringBatches = { count: 0, items: [] };
    expect(html(createElement(StockRiskTile, { tile: t.stockAtRisk }))).toContain(
      "Nessuna scorta a rischio.",
    );
  });

  it("waste: nothing recorded", () => {
    const t = fresh();
    Object.assign(t.waste, {
      valueEur: 0,
      rawValueEur: 0,
      batchValueEur: 0,
      unvaluedCount: 0,
      reasons: [],
    });
    expect(html(createElement(WasteTile, { tile: t.waste }))).toContain(
      "Nessuno spreco registrato questa settimana.",
    );
  });

  it("waste: only unpriced waste says 'Valore non disponibile' and never 0,00", () => {
    const t = fresh();
    Object.assign(t.waste, {
      valueEur: 0,
      rawValueEur: 0,
      batchValueEur: 0,
      unvaluedCount: 2,
      reasons: [],
    });
    const markup = html(createElement(WasteTile, { tile: t.waste }));
    expect(markup).toContain("Valore non disponibile");
    expect(markup).not.toContain("0,00");
    expect(markup).toContain("2 movimenti senza prezzo");
  });

  it("priceVariance", () => {
    const t = fresh();
    Object.assign(t.priceVariance, { count: 0, items: [] });
    expect(html(createElement(PriceVarianceTile, { tile: t.priceVariance }))).toContain(
      "Nessun aumento di prezzo da vedere.",
    );
  });

  it("fixedCosts: none entered", () => {
    const t = fresh();
    Object.assign(t.fixedCosts, {
      periodMonth: null,
      monthlyTotalEur: null,
      perPlateEur: null,
      reason: "no_fixed_costs",
    });
    expect(html(createElement(FixedCostsTile, { tile: t.fixedCosts }))).toContain(
      "Costi fissi non inseriti.",
    );
  });
});

describe("content", () => {
  it("plates: rows by data-recipe-key, the below-target word, the incomplete plate without a percentage", () => {
    const t = fresh();
    const markup = html(createElement(PlatesTile, { tile: t.plates }));
    expect(markup).toContain('data-recipe-key="ec000000-0000-4000-8000-000000000001"');
    expect(markup).toContain("Sotto obiettivo");
    expect(markup).toContain("In linea");
    expect(markup).toMatch(/GP\s+60,00\s+%/);
    expect(markup).toMatch(/obiettivo\s+70,00\s+%/);
    expect(markup).toContain("Costo incompleto");
    expect(markup).toContain("Ossobuco (fixture)");
    const incomplete = markup.slice(markup.indexOf("Costo incompleto"));
    expect(incomplete).not.toMatch(/\d,\d\d\s+%/);
  });

  it("plates: more incomplete plates than listed say how many more", () => {
    const t = fresh();
    t.plates.incompleteCount = 8;
    expect(html(createElement(PlatesTile, { tile: t.plates }))).toContain("e altri 7");
  });

  it("foodCost: the figure, the honest hint and what it is built on", () => {
    const markup = html(createElement(FoodCostTile, { tile: fresh().foodCost }));
    expect(markup).toMatch(/28,28\s+%/);
    expect(markup).toContain("Media dei piatti attivi, non pesata sulle vendite.");
    expect(markup).toContain("su 6 piatti");
    expect(markup).toContain("1 con costo incompleto");
  });

  it("payables: both figures and the day words from the server's days", () => {
    const markup = html(createElement(PayablesTile, { tile: fresh().payables }));
    expect(markup).toMatch(/Scaduti\s+2\s+·\s+150,50\s+€/);
    expect(markup).toMatch(/In scadenza entro 7 giorni\s+2\s+·\s+245,00\s+€/);
    expect(markup).toContain("Scaduta da 5 giorni");
    expect(markup).toContain("Scade oggi");
    expect(linksTo(markup, "/pagamenti/90000000-0000-4000-8000-000000000001")).toBe(1);
  });

  it("payables: each row is a LedgerRow with the supplier as bold title, the due words as meta and the amount trailing, one link", () => {
    const tile = fresh().payables;
    const markup = html(createElement(PayablesTile, { tile }));
    const rows = [...markup.matchAll(/<li[^>]*>(.*?)<\/li>/g)].map((m) => m[1]!);
    expect(rows).toHaveLength(tile.items.length);
    expect(rows.length).toBeGreaterThan(0);
    tile.items.forEach((item, i) => {
      const row = rows[i]!;
      // One link per row, on the whole row, with the unchanged tap-target classes.
      expect(row.match(/<a /g)).toHaveLength(1);
      expect(row).toContain(`href="${item.href}"`);
      expect(row).toContain("min-h-tap");
      // The LedgerRow structure: title (bold), meta (muted), trailing slot with the amount (numeric, bold), in this order.
      const title = row.indexOf(
        `<span data-ledger-title="" class="font-bold [overflow-wrap:anywhere]">${item.supplierName}</span>`,
      );
      const meta = row.indexOf('data-ledger-meta=""');
      const trailing = row.indexOf('data-ledger-trailing=""');
      expect(title).toBeGreaterThanOrEqual(0);
      expect(meta).toBeGreaterThan(title);
      expect(trailing).toBeGreaterThan(meta);
      expect(row.slice(meta, trailing)).toContain("text-ink-muted");
      expect(row.slice(meta, trailing)).toContain(dueWords(item.daysToDue, item.overdue));
      expect(row.slice(trailing)).toMatch(/<strong class="num">[^<]*\d[^<]*€<\/strong>/);
      expect(row.slice(trailing)).not.toContain("font-bold");
    });
  });

  it("stockAtRisk: three groups with counts, state words, quantities, and no euro", () => {
    const markup = html(createElement(StockRiskTile, { tile: fresh().stockAtRisk }));
    expect(markup).toContain("Sotto il minimo");
    expect(markup).toContain("Lotti in scadenza");
    expect(markup).toContain("Preparazioni in scadenza");
    expect(markup).toContain("Scaduto");
    expect(markup).toContain("In scadenza");
    expect(markup).toMatch(/2\s+kg/);
    expect(markup).not.toContain("€");
  });

  it("stockAtRisk: a lot with no code reads well, without 'lotto' or an empty separator", () => {
    const t = fresh();
    t.stockAtRisk.expiringLots.items[0]!.lotCode = null;
    const markup = html(createElement(StockRiskTile, { tile: t.stockAtRisk }));
    expect(markup).toContain("Farina (fixture) · ");
    expect(markup).not.toMatch(/lotto\s*(·|<)/);
    expect(markup).not.toContain("undefined");
    expect(markup).not.toContain("null");
    expect(markup).not.toContain("·  ·");
    expect(markup).not.toContain("lotto L-02");
  });

  it("stockAtRisk: a half portion is written with the Italian comma", () => {
    const t = fresh();
    t.stockAtRisk.expiringBatches.items[0]!.portions = 3.5;
    const markup = html(createElement(StockRiskTile, { tile: t.stockAtRisk }));
    expect(markup).toContain("3,5 porzioni");
    // Re-pinned on purpose by the Home redesign (founder 2026-12-03): the text, not the markup, since the tile's icon path has decimals.
    expect(markup.replace(/<[^>]+>/g, " ")).not.toContain("3.5");
    t.stockAtRisk.expiringBatches.items[0]!.portions = 1;
    expect(html(createElement(StockRiskTile, { tile: t.stockAtRisk }))).toContain("1 porzione");
  });

  it("plates and foodCost: an extreme percentage is shown, with the bar clamped", () => {
    const t = fresh();
    t.plates.worst[0]!.gpPct = -3900;
    t.foodCost.overallPct = 1450.25;
    const plates = html(createElement(PlatesTile, { tile: t.plates }));
    expect(plates).toMatch(/-3900,00\s+%/);
    expect(plates).not.toContain("NaN");
    const food = html(createElement(FoodCostTile, { tile: t.foodCost }));
    expect(food).toMatch(/1450,25\s+%/);
    expect(food).toContain('width="100"');
    expect(food).not.toContain("NaN");
  });

  it("stockAtRisk: a group with zero rows is left out", () => {
    const t = fresh();
    t.stockAtRisk.belowMin = { count: 0, items: [] };
    const markup = html(createElement(StockRiskTile, { tile: t.stockAtRisk }));
    expect(markup).not.toContain("Sotto il minimo");
    expect(markup).toContain("Lotti in scadenza");
  });

  it("waste: the week, the total, the reasons and the unpriced note", () => {
    const markup = html(createElement(WasteTile, { tile: fresh().waste }));
    expect(markup).toContain("Settimana dal 09/11 al 15/11");
    expect(markup).toMatch(/12,00\s+€/);
    expect(markup).toContain("Deteriorato");
    expect(markup).toContain("Scaduto");
    expect(markup).toContain("1 movimento senza prezzo");
    expect(markup).toMatch(/<table/);
  });

  it("todayLists: prep and order lists, and the 'Visto' badge only on a seen alert", () => {
    const t = fresh();
    const seen = renderDashboard(
      dashboardSqlSchema.parse({
        ...ownerSql(),
        todayLists: {
          ...ownerSql().todayLists,
          purchaseCount: 12,
          purchase: [purchaseDueAlert("2026-11-09T06:30:00.000Z")],
        },
      }),
      "it",
      "Europe/Rome",
    );
    if (seen.role !== "owner") throw new Error("owner expected");
    const unseen = html(createElement(TodayListsTile, { tile: t.todayLists }));
    expect(unseen).toContain("Da ordinare");
    expect(unseen).not.toContain("Visto");
    const marked = html(createElement(TodayListsTile, { tile: seen.tiles.todayLists }));
    expect(marked).toContain("Visto");
    expect(marked).toContain("e altri 11");
  });

  it("fixedCosts: the monthly amount, the month, and the honest note", () => {
    const markup = html(createElement(FixedCostsTile, { tile: fresh().fixedCosts }));
    expect(markup).toMatch(/3\.000,00\s+€\s+al mese/);
    expect(markup).toContain("novembre 2026");
    expect(markup).toContain("Non ripartiti finché non ci sono vendite.");
  });

  it("fixedCosts: the per-plate figure when there is one", () => {
    const t = fresh();
    Object.assign(t.fixedCosts, { perPlateEur: 1.5, reason: null });
    expect(html(createElement(FixedCostsTile, { tile: t.fixedCosts }))).toMatch(
      /1,50\s+€\s+a piatto/,
    );
  });

  it("priceVariance: the count and the rendered alerts", () => {
    const markup = html(createElement(PriceVarianceTile, { tile: fresh().priceVariance }));
    expect(markup).toContain("2 aumenti da vedere");
  });

  it("comingSoon: only the push list is left, no digit, no link (M22 step 12; step 15 extends this)", () => {
    const markup = html(createElement(ComingSoonTile, { keys: ["pushList"] }));
    expect(markup).toContain("Da spingere oggi");
    expect(markup.match(/Disponibile a breve/g)).toHaveLength(1);
    expect(markup).not.toContain("<a");
    expect(markup.replace(/<[^>]*>/g, "").replaceAll("&#x27;", "'")).not.toMatch(/\d/);
    expect(markup).toContain('data-tile="comingSoon"');
  });

  it("plate names that look like markup render as text", () => {
    const t = fresh();
    t.plates.worst[0]!.name = "<img src=x onerror=alert(1)>";
    const markup = html(createElement(PlatesTile, { tile: t.plates }));
    expect(markup).not.toContain("<img");
  });
});

describe("the Ieri tile (M22 step 15)", () => {
  const tileWith = (over: object = {}) => ({ ...fresh().yesterday, ...over });
  const text = (markup: string) =>
    markup
      .replace(/<[^>]*>/g, " ")
      .replaceAll("&#x27;", "'")
      .replace(/\s+/g, " ");

  it("shows the title with the business date, the five figures, their comparison and the hint", () => {
    const markup = html(
      createElement(YesterdayTile, {
        tile: tileWith({
          businessDate: "2026-11-04",
          final: true,
          compare: { ...fresh().yesterday.compare, businessDate: "2026-10-28" },
        }),
      }),
    );
    const plain = text(markup);
    expect(plain).toContain("Ieri · mercoledì 4 novembre");
    expect(plain).toContain("Coperti 5");
    expect(plain).toMatch(/Incasso netto 119,13\s€/);
    expect(plain).toMatch(/Spesa media per coperto 23,83\s€/);
    expect(plain).toMatch(/Scontrino medio 59,56\s€/);
    expect(plain).toMatch(/Food cost 29,82\s%/);
    expect(plain).toContain("mercoledì scorso 2");
    expect(plain).toContain("+3");
    expect(plain).toMatch(/\+162,1\s%/);
    expect(plain).toMatch(/Food cost 29,82\s%.*\+2,5\spt/);
    expect(plain).toMatch(/sui piatti con costo noto \(71,59\s€ di 119,13\s€\)/);
  });

  it("prints the delta words, so colour is never the only signal", () => {
    const plain = text(html(createElement(YesterdayTile, { tile: tileWith() })));
    expect(plain).toContain("in più");
    const fell = text(
      html(
        createElement(YesterdayTile, {
          tile: tileWith({ delta: { ...fresh().yesterday.delta, covers: { abs: -2, pct: -40 } } }),
        }),
      ),
    );
    expect(fell).toContain("\u22122");
    expect(fell).toContain("in meno");
  });

  it("the Provvisorio badge appears only when the day is not final", () => {
    expect(html(createElement(YesterdayTile, { tile: tileWith({ final: false }) }))).toContain(
      "Provvisorio",
    );
    expect(html(createElement(YesterdayTile, { tile: tileWith({ final: true }) }))).not.toContain(
      "Provvisorio",
    );
  });

  it("says there was no table when the final day had no cover", () => {
    const markup = html(
      createElement(YesterdayTile, {
        tile: tileWith({
          final: true,
          covers: 0,
          tables: 0,
          avgSpendPerCoverEur: null,
          avgTicketEur: null,
          foodCostPct: null,
        }),
      }),
    );
    expect(markup).toContain("Nessun tavolo chiuso ieri.");
    expect(markup).not.toContain("Coperti");
  });

  it("an unknown food cost % is a dash, never 0", () => {
    const plain = text(
      html(
        createElement(YesterdayTile, {
          tile: tileWith({ foodCostPct: null, costedSharePct: null }),
        }),
      ),
    );
    expect(plain).toContain("Food cost —");
    expect(plain).not.toContain("sui piatti con costo noto");
  });

  it("says domenica scorsa (feminine) when the comparison day is a Sunday", () => {
    const plain = text(html(createElement(YesterdayTile, { tile: tileWith() })));
    expect(plain).toContain("domenica scorsa 2");
  });

  it("P2d-2: the figures are a FactList: one dl, each label a dt and each value a .num dd", () => {
    const markup = html(createElement(YesterdayTile, { tile: tileWith() }));
    expect(markup.match(/<dl[\s>]/g)).toHaveLength(1);
    expect(markup).toContain("grid-cols-[auto_minmax(min-content,1fr)]");
    expect(markup.match(/<dt[^>]*>/g)).toHaveLength(5);
    expect(markup.match(/<dd[^>]*class="num[^"]*"/g)).toHaveLength(5);
  });

  it("M25c: one line per service under the figures, in the order of the reply", () => {
    const markup = html(createElement(YesterdayTile, { tile: tileWith() }));
    const rows = [...markup.matchAll(/<li [^>]*data-service-key="([^"]+)"[^>]*>(.*?)<\/li>/g)];
    expect(rows.map((m) => m[1])).toEqual(["pranzo", "cena"]);
    expect(rows.map((m) => text(m[2]!).trim())).toEqual([
      "Pranzo · 2 coperti · 16,36 €",
      "Cena · 5 coperti · 119,13 €",
    ]);
  });

  it("M25c: a service with one cover says coperto", () => {
    const plain = text(
      html(
        createElement(YesterdayTile, {
          tile: tileWith({
            byService: [{ key: "pranzo", name: "Pranzo", covers: 1, tables: 1, revenueNetEur: 8 }],
          }),
        }),
      ),
    );
    expect(plain).toContain("Pranzo · 1 coperto · 8,00 €");
  });

  it("M25c: three services give three lines", () => {
    const three = [
      { key: "pranzo", name: "Pranzo", covers: 2, tables: 1, revenueNetEur: 16.3637 },
      { key: "s_0123456789", name: "Aperitivo", covers: 0, tables: 0, revenueNetEur: 0 },
      { key: "cena", name: "Cena", covers: 5, tables: 2, revenueNetEur: 119.1281 },
    ];
    const markup = html(createElement(YesterdayTile, { tile: tileWith({ byService: three }) }));
    expect([...markup.matchAll(/data-service-key="/g)]).toHaveLength(3);
    expect(text(markup)).toContain("Aperitivo · 0 coperti · 0,00 €");
  });

  it("M25c: no service line when the day had no cover", () => {
    const markup = html(
      createElement(YesterdayTile, {
        tile: tileWith({
          final: true,
          covers: 0,
          tables: 0,
          avgSpendPerCoverEur: null,
          avgTicketEur: null,
          foodCostPct: null,
        }),
      }),
    );
    expect(markup).not.toContain("data-service-key");
  });

  it("M25c: a service name is text, never markup", () => {
    const markup = html(
      createElement(YesterdayTile, {
        tile: tileWith({
          byService: [
            {
              key: "x1",
              name: "<img src=x onerror=alert(1)>",
              covers: 1,
              tables: 1,
              revenueNetEur: 1,
            },
          ],
        }),
      }),
    );
    expect(markup).not.toContain("<img");
  });

  it("M25c: the compact tile keeps its headline and puts the service lines in the detail part only", () => {
    const tile = fresh().yesterday;
    const closed = collapsedHtml(createElement(YesterdayTile, { tile }));
    expect(closed).toContain(`Coperti ${tile.covers} · incasso netto`);
    expect(closed).not.toContain("data-service-key");
    expect(html(createElement(YesterdayTile, { tile }))).toContain("data-service-key");
  });

  it("M25c: the file formats only: no arithmetic on the reply's numbers", () => {
    const source = readFileSync(
      new URL("../../src/components/dashboard/yesterday-tile.tsx", import.meta.url),
      "utf8",
    );
    expect(source).not.toMatch(/toFixed|Math\.(round|floor|ceil)|reduce\(/);
    expect(source).not.toMatch(/(covers|revenueNetEur|tables)\s*[*+/-]\s*[\w(]/);
  });

  it("has exactly one link, Apri report to /report", () => {
    const markup = html(createElement(YesterdayTile, { tile: tileWith() }));
    expect([...markup.matchAll(/<a /g)]).toHaveLength(1);
    expect(linksTo(markup, "/report")).toBe(1);
    // Re-pinned on purpose by the Home redesign (founder 2026-12-03): a → go button, its words in aria-label.
    expect(markup).toContain('aria-label="Apri report"');
  });

  it("has a data-tile attribute for the e2e and the perf measurement", () => {
    expect(html(createElement(YesterdayTile, { tile: tileWith() }))).toContain(
      'data-tile="yesterday"',
    );
  });
});

describe("the Da spingere oggi tile (M23 step 14)", () => {
  const plain = (markup: string) =>
    markup
      .replace(/<[^>]*>/g, " ")
      .replaceAll("&#x27;", "'")
      .replaceAll("&gt;", ">")
      .replace(/\u00a0/g, " ")
      .replace(/\s+/g, " ");
  const tileWith = (over: object = {}) => ({ ...fresh().pushList, ...over });
  const render = (over: object = {}) => html(createElement(PushListTile, { tile: tileWith(over) }));

  it("renders the PRD sentence of the batch row with its cost at risk (AT2)", () => {
    const markup = render();
    expect(markup).toMatch(/38,00\s+€ a rischio/);
    expect(plain(markup)).toContain(
      "Spezzatino, prodotto lun, da consumare entro mer 20:00, 14 porzioni, 38,00 € a rischio → spingi Spezzatino con polenta",
    );
  });

  it("an unknown cost says 'costo non noto', never 0,00", () => {
    const markup = plain(render());
    expect(markup).toContain(
      "Ragù (demo), prodotto lun, da consumare entro mer 14:00, 6 porzioni, costo non noto",
    );
    expect(markup).not.toContain("0,00");
  });

  it("marks a plate that is pushed now with the star", () => {
    expect(plain(render())).not.toContain("★ in evidenza");
    const items = fresh().pushList.items.map((item, i) =>
      i === 1
        ? {
            ...item,
            plates: item.plates.map((p) => ({
              ...p,
              pushed: true,
              pushUntil: "2026-11-05T01:00:00Z",
            })),
          }
        : item,
    );
    expect(plain(render({ items }))).toContain("★ in evidenza");
  });

  it("names the plate in each star badge, so two badges can be told apart", () => {
    const items = fresh().pushList.items.map((item) => ({
      ...item,
      plates: item.plates.map((p) => ({ ...p, pushed: true, pushUntil: "2026-11-05T01:00:00Z" })),
    }));
    const markup = plain(render({ items }));
    for (const plate of items.flatMap((item) => item.plates)) {
      expect(markup).toContain(`${plate.name}: ★ in evidenza`);
    }
  });

  it("says how many more rows there are beyond the shown ones", () => {
    expect(plain(render({ count: 7 }))).toContain("Altri 5");
    expect(plain(render({ count: 2 }))).not.toContain("Altri");
  });

  it.each([
    [{ batches: 1, lots: 0 }, "1 scaduto da scartare"],
    [{ batches: 1, lots: 1 }, "2 scaduti da scartare"],
    [{ batches: 2, lots: 3 }, "5 scaduti da scartare"],
  ])("expired stock %j is '%s'", (expired, text) => {
    expect(plain(render({ expired }))).toContain(text);
  });

  it("no expired stock, no expired line", () => {
    expect(plain(render({ expired: { batches: 0, lots: 0 } }))).not.toContain("scadut");
  });

  it("one link only, 'Apri la lista' to /spingere", () => {
    const markup = render();
    expect(linksTo(markup, "/spingere")).toBe(1);
    expect(markup.match(/<a /g)).toHaveLength(1);
    // Re-pinned on purpose by the Home redesign (founder 2026-12-03): a → go button, its words in aria-label.
    expect(markup).toContain('aria-label="Apri la lista"');
  });

  it("an empty list says nothing is expiring by tomorrow", () => {
    const markup = plain(render({ count: 0, items: [], expired: { batches: 0, lots: 0 } }));
    expect(markup).toContain("Niente in scadenza entro domani.");
    expect(markup).not.toContain("Altri");
  });

  it("each row is found by its id", () => {
    const markup = render();
    for (const item of fresh().pushList.items)
      expect(markup).toContain(`data-push-row-id="${item.id}"`);
  });

  it("names that look like markup render as text", () => {
    const items = fresh().pushList.items.map((item) => ({
      ...item,
      name: "<img src=x onerror=alert(1)>",
    }));
    expect(render({ items })).not.toContain("<img");
  });

  it("the file does no money arithmetic: amounts go through formatEuro only", () => {
    const source = readFileSync(
      new URL("../../src/components/dashboard/push-list-tile.tsx", import.meta.url),
      "utf8",
    );
    expect(source).not.toMatch(/toFixed|Math\.(round|floor|ceil)|reduce\(/);
    expect(source).not.toMatch(/costAtRiskEur\s*[*+/-]/);
  });
});

describe("the In arrivo tile (M23 step 14)", () => {
  it("renders nothing when comingSoon is empty", () => {
    expect(html(createElement(ComingSoonTile, { keys: [] }))).toBe("");
  });
});

// M25b step 14: collapsed by default, on every width. The headline is the server's value in one line; the body is not rendered.
describe("collapsed tiles (M25b)", () => {
  it("payables: the heading, the headline, the link and a closed Dettagli button, but no rows", () => {
    const tile = fresh().payables;
    const markup = collapsedHtml(createElement(PayablesTile, { tile }));
    expect(markup).toContain("Pagamenti");
    expect(markup).toContain(`Scaduti ${tile.overdue.count} · `);
    expect(markup).toContain("Apri pagamenti");
    expect(markup).toContain("Dettagli");
    expect(markup).toContain('aria-expanded="false"');
    expect(markup).toContain('aria-controls="tile-payables-body"');
    expect(markup).not.toContain('id="tile-payables-body"');
    expect(markup).not.toContain(tile.items[0]!.supplierName);
    expect(linksTo(markup, "/pagamenti")).toBe(1);
    expect(linksTo(markup, tile.items[0]!.href)).toBe(0);
  });

  it("every tile but comingSoon has the headline and a Dettagli button; comingSoon has none", () => {
    const t = fresh();
    const elements: Array<[string, ReactElement]> = [
      ["pushList", createElement(PushListTile, { tile: t.pushList })],
      ["yesterday", createElement(YesterdayTile, { tile: t.yesterday })],
      ["todayLists", createElement(TodayListsTile, { tile: t.todayLists })],
      ["plates", createElement(PlatesTile, { tile: t.plates })],
      ["foodCost", createElement(FoodCostTile, { tile: t.foodCost })],
      ["payables", createElement(PayablesTile, { tile: t.payables })],
      ["stockAtRisk", createElement(StockRiskTile, { tile: t.stockAtRisk })],
      ["waste", createElement(WasteTile, { tile: t.waste })],
      ["priceVariance", createElement(PriceVarianceTile, { tile: t.priceVariance })],
      ["fixedCosts", createElement(FixedCostsTile, { tile: t.fixedCosts })],
    ];
    for (const [key, element] of elements) {
      const markup = collapsedHtml(element);
      expect(markup, key).toContain(`aria-controls="tile-${key}-body"`);
      expect(markup, key).not.toContain(`id="tile-${key}-body"`);
      expect(markup, key).toContain("data-headline");
    }
    const soon = collapsedHtml(createElement(ComingSoonTile, { keys: ["pushList"] }));
    expect(soon).not.toContain("Dettagli");
    expect(soon).toContain("Disponibile a breve");
  });

  it("the open provider renders the body with its id", () => {
    const markup = html(createElement(PayablesTile, { tile: fresh().payables }));
    expect(markup).toContain('id="tile-payables-body"');
    expect(markup).toContain('aria-expanded="true"');
  });

  it("the chef-facing rule holds: collapsed tiles of the admin carry no owner-only key", () => {
    const out = renderDashboard(dashboardSqlSchema.parse(adminSql()), "it", "Europe/Rome");
    expect(out.role).toBe("admin");
    const markup = collapsedHtml(createElement(DashboardTiles, { data: out }));
    const shown = [...markup.matchAll(/data-tile="([^"]+)"/g)].map((m) => m[1]);
    expect(shown.length).toBeGreaterThan(0);
    for (const key of ["todayLists", "priceVariance", "fixedCosts"]) {
      expect(shown, key).not.toContain(key);
      expect(markup, key).not.toContain(`tile-${key}-`);
    }
    // No owner-only wording or amount either: the fixed-costs headline and the price-variance headline.
    expect(markup).not.toContain("al mese");
    expect(markup).not.toContain("aumenti di prezzo");
  });
});
