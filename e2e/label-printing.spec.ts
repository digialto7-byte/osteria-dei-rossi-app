import { expect, test, type Page } from "@playwright/test";
import { addDays, venueDate } from "../src/lib/time/venue-date";
import { RAGU, seedRaguRecipe } from "./helpers/seed-recipe";
import { admin, seedInvoice, seedLocation, seedSupplier, tenantIdOf } from "./helpers/seed-invoice";
import { createOwner, requireSupabaseStack, signInWithMagicLink } from "./helpers/session";

requireSupabaseStack();

// Label printing PR 1 (docs/plans/2026-12-13-label-and-comanda-printing.md, ADR-052) on a phone (360 px, Chromium). A web app cannot print
// silently and no test can drive a real Brother printer or the OS print sheet: this checks what the browser hands to the print sheet. The
// print media shows only the label, and Chromium's PDF of the page (the same layout the print sheet gets) is one page of exactly 62 mm × the
// venue's length (to a CSS pixel: 0.26 mm). Fake data only.

const BEEF = "Manzo muscolo (demo)";
const MM_PER_PT = 25.4 / 72;
const PX_MM = 25.4 / 96;

/** The size of every page of the page's PDF, in mm, with the print CSS page size honoured. */
async function pdfPages(page: Page): Promise<{ width: number; height: number }[]> {
  const pdf = (await page.pdf({ preferCSSPageSize: true })).toString("latin1");
  return [...pdf.matchAll(/\/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]/g)].map((m) => ({
    width: Number(m[1]) * MM_PER_PT,
    height: Number(m[2]) * MM_PER_PT,
  }));
}

async function expectOnePage(page: Page, widthMm: number, heightMm: number) {
  const pages = await pdfPages(page);
  expect(pages).toHaveLength(1);
  expect(Math.abs(pages[0]!.width - widthMm)).toBeLessThan(PX_MM);
  expect(Math.abs(pages[0]!.height - heightMm)).toBeLessThan(PX_MM);
}

/** A signed-in owner whose tenant holds the beef lots (approved into Cella, supplier lot L-P1) and the Ragù recipe. */
async function setup(page: Page) {
  await signInWithMagicLink(page, createOwner());
  const tenantId = await tenantIdOf(page);
  const today = venueDate(new Date());
  const db = admin();
  const supplierId = await seedSupplier(db, tenantId, { paymentTermsDays: 30 });
  const cellaId = await seedLocation(db, tenantId, "Cella (demo)");
  const made = await db
    .from("ingredient")
    .insert({ tenant_id: tenantId, name: BEEF, base_unit: "kg" })
    .select("id")
    .single();
  expect(made.error).toBeNull();
  const beefId = made.data!.id as string;
  const invoiceId = await seedInvoice(
    db,
    tenantId,
    {
      name: "fattura-etichette-demo.pdf",
      supplierId,
      invoiceDate: addDays(today, -1),
      lines: [
        {
          description: "Manzo muscolo (demo) lotto L-P1",
          qty: 3,
          unit: "kg" as const,
          unitPrice: 10,
          mappedTo: BEEF,
          lotCode: "L-P1",
          expiry: addDays(today, 4),
        },
      ],
    },
    { [BEEF]: beefId },
  );
  const approved = await page.request.post(`/api/invoices/${invoiceId}/approve`, {
    data: { locationId: cellaId },
  });
  expect(approved.status()).toBe(200);
  await seedRaguRecipe(page, beefId);
  return { beefId };
}

/** Produces one Ragù of 2 kg through the screens; ends on its label page and returns the batch id. */
async function produceRagu(page: Page): Promise<string> {
  await page.goto("/produzione/nuova");
  const recipe = page.getByRole("combobox", { name: "Ricetta" });
  await expect(recipe.locator("option", { hasText: RAGU })).toHaveCount(1);
  await recipe.selectOption({ label: RAGU });
  await page.getByRole("textbox", { name: "Quantità prodotta" }).fill("2");
  await Promise.all([
    page.waitForResponse((r) => r.url().includes("/api/batches/proposal") && r.ok()),
    page.getByRole("button", { name: "Calcola", exact: true }).click(),
  ]);
  await expect(page.getByLabel("Porzioni")).toHaveValue("10");
  await Promise.all([
    page.waitForResponse(
      (r) => r.url().endsWith("/api/batches") && r.request().method() === "POST",
    ),
    page.getByRole("button", { name: "Registra produzione", exact: true }).click(),
  ]);
  await page.waitForURL(/\/produzione\/[0-9a-f-]+\/etichetta\?nuovo=1/);
  return /\/produzione\/([0-9a-f-]+)\/etichetta/.exec(page.url())![1]!;
}

test.describe("label printing on a phone (360 px)", () => {
  test("the batch label prints as one 62 × 40 mm page with the QR of the batch; the settings change its size", async ({
    page,
  }) => {
    const { beefId } = await setup(page);
    const batchId = await produceRagu(page);
    const origin = new URL(page.url()).origin;

    // Screen: the preview, the button, the device mode. The sheet itself is hidden on screen.
    await expect(page.getByTestId("print-preview")).toBeVisible();
    await expect(page.getByRole("button", { name: "Stampa etichetta", exact: true })).toBeVisible();
    await expect(page.getByTestId("print-mode")).toHaveText("Questo dispositivo: browser");
    await expect(page.getByTestId("print-sheet")).toBeHidden();
    await expect(page.getByTestId("print-overflow")).toHaveCount(0);
    const sheet = page.getByTestId("print-sheet");
    await expect(sheet.getByTestId("qr-code")).toHaveAttribute(
      "data-qr-text",
      `${origin}/produzione/${batchId}`,
    );

    // Print media: only the sheet; it holds the label's facts and no euro value.
    await page.emulateMedia({ media: "print" });
    await expect(sheet).toBeVisible();
    await expect(page.locator("main")).toBeHidden();
    const text = await sheet.innerText();
    expect(text).toContain(RAGU);
    expect(text).toMatch(/Da consumare entro: /);
    expect(text).toContain("Porzioni: 10");
    expect(text).toMatch(/Lotto: \S+/);
    expect(text).toMatch(/Operatore: \S+/);
    expect(text).not.toContain("€");
    await expectOnePage(page, 62, 40);
    await page.emulateMedia({ media: "screen" });

    // The owner changes the length and the scale on Impostazioni › Stampa; the next label follows (41 mm at 103 %: the @page is rounded up to 63,9 × 42,3 mm, never shorter than the label; the test page is at least 42 mm, so 43,3 mm).
    await page.getByRole("link", { name: /Impostazioni di stampa/ }).click();
    await page.waitForURL("**/impostazioni/stampa");
    await page.getByRole("textbox", { name: "Lunghezza etichetta (mm)" }).fill("41");
    await page.getByRole("textbox", { name: "Scala di stampa (%)" }).fill("103");
    await page.getByRole("button", { name: "Salva", exact: true }).click();
    await expect(
      page.getByRole("status").filter({ hasText: "Impostazioni di stampa salvate." }),
    ).toBeVisible();

    // The test print: a 50 mm ruler and a 40 × 20 mm box, at the new scale; the measured-line helper suggests a scale.
    await expect(page.getByTestId("print-mode")).toHaveText("Questo dispositivo: browser");
    await page.getByRole("textbox", { name: "Quanto misura la linea stampata (mm)" }).fill("45");
    await expect(page.getByTestId("scale-suggestion")).toHaveText("Scala suggerita: 114 %");
    await page.emulateMedia({ media: "print" });
    await expect(page.getByTestId("print-sheet").getByTestId("test-box")).toBeVisible();
    await expectOnePage(page, 63.9, 43.3);
    await page.emulateMedia({ media: "screen" });

    await page.goto(`/produzione/${batchId}/etichetta`);
    await expect(page.getByTestId("print-preview")).toBeVisible();
    await page.emulateMedia({ media: "print" });
    await expectOnePage(page, 63.9, 42.3);
    await page.emulateMedia({ media: "screen" });

    // The decant label of the received lot: ingredient, supplier's lot and use-by, no QR.
    await page.goto(`/magazzino/${beefId}`);
    await page
      .getByRole("link", { name: /^Etichetta/ })
      .first()
      .click();
    await page.waitForURL(/\/magazzino\/[0-9a-f-]+\/lotto\/[0-9a-f-]+\/etichetta$/);
    const decant = page.getByTestId("print-sheet");
    await page.emulateMedia({ media: "print" });
    await expect(decant).toBeVisible();
    const decantText = await decant.innerText();
    expect(decantText).toContain(BEEF);
    expect(decantText).toContain("Lotto fornitore: L-P1");
    expect(decantText).toMatch(/Scadenza fornitore: \d{2}\/\d{2}\/\d{4}/);
    await expect(decant.getByTestId("qr-code")).toHaveCount(0);
    await expectOnePage(page, 63.9, 42.3);
  });

  test("another tenant's batch id opens no label (the QR carries only the id; RLS decides)", async ({
    page,
  }) => {
    await setup(page);
    const batchId = await produceRagu(page);
    await page.context().clearCookies();
    await signInWithMagicLink(page, createOwner());
    await page.goto(`/produzione/${batchId}/etichetta`);
    await expect(page.getByText("Lotto non trovato", { exact: false })).toBeVisible();
    await expect(page.getByTestId("print-sheet")).toHaveCount(0);
    expect((await page.request.get(`/api/batches/${batchId}/label`)).status()).toBe(404);
  });
});
