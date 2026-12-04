import { expect, test, type Page } from "@playwright/test";
import { SEEDED, seedDashboardTenant } from "./helpers/seed-dashboard";
import { newContext } from "./helpers/order-ui";
import { admin, tenantIdOf } from "./helpers/seed-invoice";
import {
  createOwner,
  createStaff,
  expectPhoneFriendly,
  requireSupabaseStack,
  signInWithMagicLink,
} from "./helpers/session";
import { MIN_MEASURED_TAP_PX } from "./helpers/tap";

requireSupabaseStack();

// Owner dashboard plan §5 step 14: Home as the dashboard, on a phone (360 x 740) and on a laptop (1280 x 800). The owner's
// tenant is seeded through the real API (helpers/seed-dashboard.ts) in a beforeAll, so any test can run alone (--grep or a
// retry); the tests sign in to that tenant.
// Tiles are found by their data attributes, never by position; "absent" is asserted only after the dashboard has settled;
// amounts are matched with \s+ (a no-break space precedes the euro sign); no assertion rests on an exact sub-pixel value.
// Fake data only.
//
// M25b: Home opens with the open alerts, then the compact tiles (a headline, the tile's link and a "Dettagli" button; the body is only in the
// page while a tile is open), then the to-dos. The tests that read a tile's body open it first and check `aria-expanded`.

test.describe.configure({ mode: "serial" });

const tile = (page: Page, key: string) => page.locator(`main [data-tile="${key}"]`);
const tiles = (page: Page) => page.locator('main [data-testid="dashboard-tiles"]');
const nav = (page: Page) => page.getByRole("navigation", { name: "Menu principale" });

// The owner's tiles in order (src/lib/dashboard/dashboard-view.ts). "comingSoon" has no body and no button.
const TILE_KEYS = [
  "pushList",
  "yesterday",
  "todayLists",
  "plates",
  "foodCost",
  "payables",
  "stockAtRisk",
  "waste",
  "priceVariance",
  "fixedCosts",
];

/** Opens one tile with its "Dettagli" button and waits until the toggle says it is open. */
async function openTile(page: Page, key: string) {
  const button = tile(page, key).getByRole("button", { name: "Dettagli", exact: true });
  await button.click();
  await expect(button).toHaveAttribute("aria-expanded", "true");
}

let owner: { email: string; tenantId: string } | null = null;

// Serial mode re-runs this in a fresh worker after a failure, which seeds a new tenant: no test depends on another.
test.beforeAll(async ({ browser }, testInfo) => {
  const { context, page } = await newContext(browser, testInfo.project.use);
  try {
    const email = createOwner();
    await signInWithMagicLink(page, email, "/");
    const tenantId = await tenantIdOf(page);
    await seedDashboardTenant(page, admin(), tenantId);
    owner = { email, tenantId };
  } finally {
    await context.close();
  }
});

async function signInAsOwner(page: Page) {
  if (!owner) throw new Error("The beforeAll seeding did not run");
  await signInWithMagicLink(page, owner.email, "/");
}

/** Signs the current browser out and in as someone else of the same tenant. */
async function switchTo(page: Page, role: "admin" | "chef") {
  await page.context().clearCookies();
  await signInWithMagicLink(page, await createStaff(owner!.tenantId, role));
}

async function expectPhoneFriendlyBothThemes(page: Page) {
  await expectPhoneFriendly(page);
  await page.emulateMedia({ colorScheme: "dark" });
  await expectPhoneFriendly(page);
  await page.emulateMedia({ colorScheme: "light" });
}

test.describe("the owner's dashboard on a phone (360 px)", () => {
  test("seeded owner: the tiles, then the to-dos (no Notifiche box: no open alert), with the seeded figures", async ({
    page,
  }) => {
    await signInAsOwner(page);
    await expect(tiles(page)).toBeVisible();
    await page.waitForLoadState("networkidle");

    // Home «Notifiche» (founder 2026-12-03) is not rendered with no open alert (none is seeded), so the tiles come before the to-do block
    // (first steps). Two positions, one evaluate.
    await expect(page.locator("main summary", { hasText: /^Primi passi · / })).toBeVisible();
    const tops = await page.evaluate(() => {
      const top = (el: Element | null | undefined) => el?.getBoundingClientRect().top ?? null;
      const headings = [...document.querySelectorAll("main h2")];
      return {
        notifiche: headings.find((h) => h.textContent?.trim() === "Notifiche") ?? null,
        tiles: top(document.querySelector('main [data-testid="dashboard-tiles"]')),
        steps: top(
          [...document.querySelectorAll("main details summary")].find((el) =>
            el.textContent?.trim().startsWith("Primi passi · "),
          ),
        ),
      };
    });
    expect(tops.notifiche).toBeNull();
    expect(tops.tiles).not.toBeNull();
    expect(tops.steps).not.toBeNull();
    expect(tops.tiles!).toBeLessThan(tops.steps!);

    // The tiles start collapsed: a headline and the link, and no body.
    await expect(
      tile(page, "payables").getByRole("button", { name: "Dettagli", exact: true }),
    ).toHaveAttribute("aria-expanded", "false");
    await expect(tile(page, "plates").locator("tr[data-recipe-key]")).toHaveCount(0);
    for (const key of TILE_KEYS) await openTile(page, key);

    // Margini dei piatti: the seeded plates by recipe key, with the word that says below or on target.
    const plates = tile(page, "plates");
    await expect(plates.locator("tr[data-recipe-key]")).toHaveCount(2);
    await expect(
      plates.locator("tr[data-recipe-key]", { hasText: SEEDED.plates.below }),
    ).toContainText("Sotto obiettivo");
    await expect(
      plates.locator("tr[data-recipe-key]", { hasText: SEEDED.plates.ok }),
    ).toContainText("In linea");
    await expect(plates.getByText("Costo incompleto")).toBeVisible();
    await expect(plates.getByText(SEEDED.plates.incomplete)).toBeVisible();

    await expect(tile(page, "foodCost")).toContainText(SEEDED.texts.foodCost);
    await expect(tile(page, "foodCost")).toContainText("non pesata sulle vendite");
    await expect(tile(page, "payables")).toContainText(SEEDED.texts.overdue);
    await expect(tile(page, "payables")).toContainText(SEEDED.texts.dueSoon);
    await expect(tile(page, "stockAtRisk")).toContainText(SEEDED.belowMin);
    await expect(tile(page, "stockAtRisk")).toContainText(SEEDED.lotCode);
    await expect(tile(page, "waste")).toContainText(SEEDED.texts.waste);
    await expect(tile(page, "fixedCosts")).toContainText(SEEDED.texts.fixed);
    await expect(tile(page, "fixedCosts")).toContainText(
      "Non ripartiti finché non ci sono vendite.",
    );

    // M23: the push list is a real tile, with one link to the list, and nothing is "in arrivo" any more.
    const push = tile(page, "pushList");
    await expect(push).toBeVisible();
    await expect(
      push.getByRole("heading", { name: "Da spingere oggi", exact: true }),
    ).toBeVisible();
    await expect(push.getByRole("link", { name: "Apri la lista" })).toHaveAttribute(
      "href",
      "/spingere",
    );
    await expect(tile(page, "comingSoon")).toHaveCount(0);
  });

  test("a phone-friendly page in light and dark, with tile links of at least 44 px", async ({
    page,
  }) => {
    await signInAsOwner(page);
    await expect(tiles(page)).toBeVisible();
    await page.waitForLoadState("networkidle");
    await expectPhoneFriendlyBothThemes(page);
    // Every tile is opened first, so the links inside the bodies are measured too.
    for (const key of TILE_KEYS) await openTile(page, key);

    // expectPhoneFriendly does not measure `main a`: the tile links are measured here, in one pass.
    const small = await page.evaluate((min) => {
      return [...document.querySelectorAll<HTMLElement>("main [data-tile] a")]
        .filter((a) => a.getBoundingClientRect().width > 0)
        .filter((a) => a.getBoundingClientRect().height < min)
        .map((a) => `${a.getBoundingClientRect().height} ${a.outerHTML.slice(0, 120)}`);
    }, MIN_MEASURED_TAP_PX);
    expect(small).toEqual([]);
  });

  test("Apri pagamenti leads to the payables", async ({ page }) => {
    await signInAsOwner(page);
    await expect(tile(page, "payables")).toBeVisible();
    await tile(page, "payables").getByRole("link", { name: "Apri pagamenti" }).click();
    await page.waitForURL((url) => url.pathname === "/pagamenti");
    await expect(page.getByRole("heading", { name: "Pagamenti", exact: true })).toBeVisible();
  });
});

test.describe("other roles", () => {
  test("the admin gets the dashboard without the Costi fissi tile", async ({ page }) => {
    await signInAsOwner(page);
    await switchTo(page, "admin");
    await expect(tiles(page)).toBeVisible();
    await expect(tile(page, "payables")).toBeVisible();
    await page.waitForLoadState("networkidle");
    await expect(tile(page, "fixedCosts")).toHaveCount(0);
    await expect(tile(page, "priceVariance")).toHaveCount(0);
    await expect(tile(page, "todayLists")).toHaveCount(0);
    expect(await page.locator("main").innerText()).not.toMatch(/Costi fissi/);
  });

  test("the chef keeps the action list: no tiles, no euro sign, and the endpoint says 403", async ({
    page,
  }) => {
    await signInAsOwner(page);
    await switchTo(page, "chef");
    // M25b: "Cosa preparare" (a second link to /avvisi) is gone; the Notifiche box shows only with an open alert (none is seeded).
    await expect(page.locator("main").getByRole("heading", { level: 1 })).toBeVisible();
    await expect(
      page.locator("main").getByRole("heading", { name: "Notifiche", exact: true }),
    ).toHaveCount(0);
    await page.waitForLoadState("networkidle");
    await expect(tiles(page)).toHaveCount(0);
    expect(await page.locator("main").innerText()).not.toContain("€");
    const refused = await page.request.get("/api/dashboard");
    expect(refused.status()).toBe(403);
  });
});

test.describe("the laptop (1280 x 800)", () => {
  test("the tiles form a grid, main is wide and the sidebar is there", async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 800 });
    await signInAsOwner(page);
    await expect(tiles(page)).toBeVisible();
    await page.waitForLoadState("networkidle");

    // Retried, not one-shot (an element can be replaced while the page renders; main CI, 455df83).
    await expect
      .poll(() =>
        tiles(page).evaluate(
          (el) => getComputedStyle(el).gridTemplateColumns.split(" ").filter(Boolean).length,
        ),
      )
      .toBeGreaterThanOrEqual(2);
    const main = await page.locator("main").boundingBox();
    expect(main!.width).toBeGreaterThan(448);
    await expect(nav(page)).toBeVisible();
  });
});

test.describe("an empty tenant", () => {
  // Re-pinned on purpose by the Home redesign (founder, December 2026): an empty tile prints no «Nessun…» line; it shows its title and
  // «Dettagli ▾», and the explanation is read after opening it (was: the collapsed tile's headline).
  test("every tile shows its empty text, and no placeholder tile is left", async ({ page }) => {
    await signInWithMagicLink(page, createOwner(), "/");
    await expect(tiles(page)).toBeVisible();
    await page.waitForLoadState("networkidle");

    const empty: Array<[string, string]> = [
      ["todayLists", "Niente da preparare o da ordinare oggi."],
      ["plates", "Nessun piatto attivo."],
      ["foodCost", "Nessun piatto con costo completo."],
      ["payables", "Nessun pagamento scaduto o in scadenza nei prossimi 7 giorni."],
      ["stockAtRisk", "Nessuna scorta a rischio."],
      ["waste", "Nessuno spreco registrato questa settimana."],
      ["priceVariance", "Nessun aumento di prezzo da vedere."],
      ["fixedCosts", "Costi fissi non inseriti."],
      ["pushList", "Niente in scadenza entro domani."],
    ];
    for (const [key, text] of empty) {
      await expect(tile(page, key).locator("[data-headline]")).toHaveCount(0);
      await expect(tile(page, key)).not.toContainText(text);
      await openTile(page, key);
      await expect(tile(page, key)).toContainText(text);
    }
    await expect(tile(page, "comingSoon")).toHaveCount(0);
    // M25c: with no table closed yesterday the Ieri tile holds no service line.
    await expect(tile(page, "yesterday").locator("[data-service-key]")).toHaveCount(0);
  });
});
