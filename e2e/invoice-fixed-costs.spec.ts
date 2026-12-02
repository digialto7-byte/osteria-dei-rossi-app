import { expect, test } from "@playwright/test";
import { romeDate } from "../tests/helpers/rome-midnight";
import { admin, seedInvoice, seedLocation, seedSupplier, tenantIdOf } from "./helpers/seed-invoice";
import {
  createOwner,
  expectPhoneFriendly,
  requireSupabaseStack,
  signInWithMagicLink,
} from "./helpers/session";

requireSupabaseStack();

// Invoice fixed costs (docs/plans/2026-12-02-invoice-fixed-costs.md), one path on a phone: an approved
// electricity bill (one non-stock line) is linked to Utenze on its page, and Costi shows it «da fatture».
// The invoice is seeded in the state the review leaves behind and approved through the real route.
// Fake data only ("(demo)" names, invented amounts).

test("the owner links an approved electricity bill to Utenze and reads it «da fatture» on Costi", async ({
  page,
}) => {
  await signInWithMagicLink(page, createOwner());
  const tenantId = await tenantIdOf(page);
  const db = admin();
  const supplierId = await seedSupplier(db, tenantId, { paymentTermsDays: 30 });
  await seedLocation(db, tenantId);
  const centre = await db
    .from("cost_centre")
    .insert({ tenant_id: tenantId, name: "Utenze (demo)" })
    .select("id")
    .single();
  expect(centre.error).toBeNull();
  const invoiceId = await seedInvoice(db, tenantId, {
    name: "bolletta-luce-demo.pdf",
    supplierId,
    invoiceDate: romeDate(),
    lines: [
      {
        description: "Energia elettrica (demo)",
        qty: 1,
        unitPrice: 100,
        costCentreId: centre.data!.id as string,
      },
    ],
  });
  const approved = await page.request.post(`/api/invoices/${invoiceId}/approve`, { data: {} });
  expect(approved.status()).toBe(200);

  await page.goto(`/fatture/${invoiceId}`);
  const card = page.getByTestId("fixed-cost-picker");
  await expect(card.getByTestId("fixed-cost-net")).toContainText("100,00");
  await card.getByLabel("Costo fisso").selectOption("utilities");
  await card.getByRole("button", { name: "Salva" }).click();
  await expect(card.getByText("Salvato.")).toBeVisible();
  await expectPhoneFriendly(page);

  await page.goto("/costi");
  const row = page.getByTestId("fixed-cost-row-utilities");
  await expect(row).toContainText("Utenze");
  await expect(row).toContainText("da fatture");
  await expect(row).toContainText("100,00");
  await expectPhoneFriendly(page);
});
