import { expect, test } from "@playwright/test";
import { computedContrast } from "./helpers/design";
import { createOwner, requireSupabaseStack, signInWithMagicLink } from "./helpers/session";

requireSupabaseStack();

// P2d-1 (ADR-045): Home wears Costì, and so do Spingere, Altro and Avvisi. One page per root (/, /spingere, /altro, /avvisi), light and dark,
// read from the computed styles: the body is Off-white / Charcoal, the band is the venue Forest, the h1 is Montserrat, and Home's first
// action (the «Carica una fattura» row of «Da fare»; re-pinned on purpose by the Home redesign, founder December 2026: there is no
// primary button any more) is readable on its card. Every computed read is polled, and only after the heading is visible. Fake data only; the pages are
// read empty.

const BODY = { light: "rgb(247, 248, 246)", dark: "rgb(31, 41, 51)" };
const PAGES = [
  { path: "/", title: /^Ciao, / },
  { path: "/spingere", title: "Da spingere" },
  { path: "/altro", title: "Altro" },
  { path: "/avvisi", title: "Avvisi" },
] as const;

test.describe("Home wears the Costì look", () => {
  test.setTimeout(120_000);

  test("body, band, heading face and primary, in light and dark, on each root", async ({
    page,
  }) => {
    await signInWithMagicLink(page, createOwner());
    const firstFamily = (stack: string) => stack.split(",")[0]!.trim();

    for (const { path, title } of PAGES) {
      await page.goto(path);
      const heading = page.locator("main").getByRole("heading", { level: 1, name: title });
      await expect(heading, path).toBeVisible();
      for (const scheme of ["light", "dark"] as const) {
        await page.emulateMedia({ colorScheme: scheme });
        await expect(page.locator("body"), `${path} ${scheme}`).toHaveCSS(
          "background-color",
          BODY[scheme],
        );
        await expect(page.locator("header.band"), `${path} ${scheme}`).toHaveCSS(
          "background-color",
          "rgb(28, 65, 48)",
        );
        // Polled: a one-shot read of an h1 replaced while the page renders returns an empty computed style (main CI, 455df83).
        await expect
          .poll(
            async () =>
              firstFamily(await heading.evaluate((el) => getComputedStyle(el).fontFamily)),
            { message: `${path} ${scheme}` },
          )
          .toMatch(/Montserrat/i);
      }
      await page.emulateMedia({ colorScheme: "light" });
    }

    // Home's first action: the row title on its «Da fare» card is at least 4.5:1 in both schemes, read once the colours have settled.
    // Re-pinned on purpose by the Home redesign (founder, December 2026): was the primary button's label on its fill.
    await page.goto("/");
    const row = page.locator("main").getByRole("link", { name: /^Carica una fattura/ });
    await expect(row).toBeVisible();
    const title = row.locator("span.font-bold").first();
    // The «Da fare» card itself (nested sections also hold its heading): its aria-labelledby names its own title.
    const card = page.locator('main section[aria-labelledby="home-todo-title"]');
    for (const scheme of ["light", "dark"] as const) {
      await page.emulateMedia({ colorScheme: scheme });
      // Settle first: the scheme switch transitions colour, so a mid-transition read could pass the check for the other scheme.
      await expect(page.locator("body"), `action ${scheme}`).toHaveCSS(
        "background-color",
        BODY[scheme],
      );
      await expect
        .poll(
          async () =>
            computedContrast(
              await title.evaluate((el) => getComputedStyle(el).color),
              await card.evaluate((el) => getComputedStyle(el).backgroundColor),
            ),
          { message: `action ${scheme}` },
        )
        .toBeGreaterThanOrEqual(4.5);
    }
  });
});
