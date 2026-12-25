import { expect, test, type BrowserContext, type Page } from "@playwright/test";
import { tenantIdOf } from "./helpers/seed-invoice";
import { seedFiringCatalogue } from "./helpers/seed-firing";
import { createWaiter, seedTables, WAITER_A } from "./helpers/seed-menu-tables";
import { goOffline, goOnline } from "./helpers/offline";
import {
  closeContexts,
  dish,
  lineRow,
  newContext,
  openTableAndOrder,
  send,
  tab,
  tapDish,
  unfoldSent,
} from "./helpers/order-ui";
import {
  createOwner,
  createStaff,
  requireSupabaseStack,
  signInWithMagicLink,
} from "./helpers/session";

requireSupabaseStack();

// Comanda printing PR 2 (docs/plans/2026-12-13-label-and-comanda-printing.md §6, ADR-052) on a phone (360 px, Chromium). No test can drive the
// OS print sheet or the Brother: window.print is replaced by a counter that fires `beforeprint`, and the page Chromium would print is checked
// through print media and its PDF (one page per ticket, 62 mm wide). Fake data only.
//   switch on   the waiter's «Invia» opens the print sheet once, by itself, after the server applied the send: the ticket of that send;
//               «Ristampa comanda» on the table and «Ristampa» on the kitchen card print it again, marked RISTAMPA
//   switch off  a send prints nothing

const MM_PER_PT = 25.4 / 72;
const TABLE = "Tavolo 1 (demo)";

/** Replaces window.print with a counter (the OS print sheet cannot be driven from a test); runs before every page of the context. */
async function stubPrint(page: Page) {
  await page.addInitScript(() => {
    const w = window as unknown as { __prints: number };
    w.__prints = 0;
    window.print = () => {
      w.__prints += 1;
      window.dispatchEvent(new Event("beforeprint"));
    };
  });
}
const prints = (page: Page) =>
  page.evaluate(() => (window as unknown as { __prints: number }).__prints);

async function pdfPages(page: Page): Promise<{ width: number; height: number }[]> {
  const pdf = (await page.pdf({ preferCSSPageSize: true })).toString("latin1");
  return [...pdf.matchAll(/\/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]/g)].map((m) => ({
    width: Number(m[1]) * MM_PER_PT,
    height: Number(m[2]) * MM_PER_PT,
  }));
}

/** The print media shows only the sheet; returns its text. */
async function printedText(page: Page): Promise<string> {
  await page.emulateMedia({ media: "print" });
  const sheet = page.getByTestId("print-sheet");
  await expect(sheet).toBeVisible();
  await expect(page.locator("main")).toBeHidden();
  const text = await sheet.innerText();
  const pages = await pdfPages(page);
  expect(pages).toHaveLength(1);
  expect(Math.abs(pages[0]!.width - 62)).toBeLessThan(0.3);
  expect(pages[0]!.height).toBeGreaterThanOrEqual(30 - 0.3);
  await page.emulateMedia({ media: "screen" });
  return text;
}

test.describe("comanda printing on a phone (360 px)", () => {
  test.setTimeout(300_000);
  const opened: BrowserContext[] = [];
  test.afterEach(({}, testInfo) => closeContexts(opened, testInfo));

  test("switch on: the send prints its ticket once, by itself; Ristampa on the table and in the kitchen; switch off: nothing", async ({
    page,
    browser,
  }, testInfo) => {
    await signInWithMagicLink(page, createOwner());
    const tenantId = await tenantIdOf(page);
    const ids = await seedFiringCatalogue(page, tenantId);
    const tables = await seedTables(page, [TABLE]);
    const on = await page.request.patch("/api/settings/venue", { data: { comandaPrint: true } });
    expect(on.status(), await on.text()).toBe(200);

    const a = await newContext(browser, testInfo.project.use);
    opened.push(a.context);
    await stubPrint(a.page);
    await signInWithMagicLink(a.page, await createWaiter(tenantId, WAITER_A), "/tavoli");
    const sessionId = await openTableAndOrder(a.page, tables[TABLE]!);
    await tab(a.page, /^Primi/).click();
    await tapDish(a.page, sessionId, dish(a.page, ids.tagliatelle));
    await send(a.page, sessionId, "Invia in cucina: Primi, 1 piatto");

    // After the applied send: the bar, one automatic print, the ticket on 62 mm paper.
    const bar = a.page.getByRole("dialog", { name: "Stampa della comanda" });
    await expect(bar).toContainText(`Comanda pronta: ${TABLE}`);
    await expect.poll(() => prints(a.page)).toBe(1);
    const text = await printedText(a.page);
    expect(text).toContain(TABLE);
    expect(text).toContain("1ª uscita");
    expect(text).toContain(WAITER_A);
    expect(text).toContain("1 × Tagliatelle al ragù (demo)");
    expect(text).not.toContain("€");
    expect(text).not.toContain("RISTAMPA");
    await bar.getByRole("button", { name: "Chiudi" }).click();
    await expect(bar).toHaveCount(0);

    // «Ristampa comanda» on the table: the same ticket, marked RISTAMPA; nothing prints until the button is tapped.
    await unfoldSent(a.page, "Primi");
    await a.page.getByRole("button", { name: "Ristampa la comanda di Primi" }).click();
    await expect(bar).toContainText(`Comanda pronta: ${TABLE}`);
    expect(await prints(a.page)).toBe(1);
    await bar.getByRole("button", { name: "Stampa comanda" }).click();
    await expect.poll(() => prints(a.page)).toBe(2);
    expect(await printedText(a.page)).toContain("RISTAMPA");
    await bar.getByRole("button", { name: "Chiudi" }).click();

    // The chef's «Ristampa» on the kitchen card.
    const chef = await newContext(browser, testInfo.project.use);
    opened.push(chef.context);
    await stubPrint(chef.page);
    await signInWithMagicLink(chef.page, await createStaff(tenantId, "chef"));
    await chef.page.goto("/cucina");
    await chef.page
      .getByRole("button", { name: `Ristampa la comanda di ${TABLE}, 1ª uscita` })
      .click();
    const chefBar = chef.page.getByRole("dialog", { name: "Stampa della comanda" });
    await expect(chefBar).toBeVisible();
    await chefBar.getByRole("button", { name: "Stampa comanda" }).click();
    await expect.poll(() => prints(chef.page)).toBe(1);
    const kitchenText = await printedText(chef.page);
    expect(kitchenText).toContain("RISTAMPA");
    expect(kitchenText).toContain("1 × Tagliatelle al ragù (demo)");

    // Switch off: a send prints nothing. The page reads the setting when it loads.
    const off = await page.request.patch("/api/settings/venue", { data: { comandaPrint: false } });
    expect(off.status()).toBe(200);
    await a.page.reload();
    await tab(a.page, /^Primi/).click();
    await tapDish(a.page, sessionId, dish(a.page, ids.tagliatelle));
    await send(a.page, sessionId, "Invia in cucina: Primi, 1 piatto");
    await a.page.waitForTimeout(1_500);
    await expect(bar).toHaveCount(0);
    expect(await prints(a.page)).toBe(0);
  });

  test("a send with the switch on but replayed later (queued offline) prints nothing by itself", async ({
    page,
    browser,
  }, testInfo) => {
    await signInWithMagicLink(page, createOwner());
    const tenantId = await tenantIdOf(page);
    const ids = await seedFiringCatalogue(page, tenantId);
    const tables = await seedTables(page, [TABLE]);
    expect(
      (await page.request.patch("/api/settings/venue", { data: { comandaPrint: true } })).status(),
    ).toBe(200);

    const a = await newContext(browser, testInfo.project.use);
    opened.push(a.context);
    await stubPrint(a.page);
    await signInWithMagicLink(a.page, await createWaiter(tenantId, WAITER_A), "/tavoli");
    const sessionId = await openTableAndOrder(a.page, tables[TABLE]!);
    await tab(a.page, /^Primi/).click();
    const line = await tapDish(a.page, sessionId, dish(a.page, ids.tagliatelle));
    // The dish as read back from the server, not only as queued: between the sync reply and the next read of the order the line is in
    // neither, so a connection cut in that gap leaves the sheet without it and there is nothing to send.
    await expect(lineRow(a.page, line).filter({ hasNotText: /In coda/ })).toBeVisible();

    await goOffline(a.context);
    await a.page
      .getByRole("button", { name: "Invia in cucina: Primi, 1 piatto", exact: true })
      .click();
    await expect(a.page.getByText("In coda per la cucina")).toHaveCount(1);
    await goOnline(a.context);
    // The replay carries the send; no open-ended wait on a single response (it may already have gone).
    await expect(a.page.getByText(/In coda/)).toHaveCount(0, { timeout: 30_000 });
    await a.page.waitForTimeout(1_500);
    await expect(a.page.getByRole("dialog", { name: "Stampa della comanda" })).toHaveCount(0);
    expect(await prints(a.page)).toBe(0);
  });
});
