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

// Fixed costs = cost centres (founder 2026-12-03), one path on a phone: an approved electricity bill (one non-stock line
// booked to a cost centre) shows on Costi «da fatture» under its centre, with no linking step; the invoice page has no
// «Costo fisso» picker any more, and the centre's «Conta nei costi fissi» switch lives in Costi fissi. The invoice is seeded
// in the state the review leaves behind and approved through the real route. Fake data only ("(demo)" names, invented amounts).

test("an approved bill counts under its cost centre «da fatture» on Costi, with no link", async ({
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
  await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
  await expect(page.getByTestId("fixed-cost-picker")).toHaveCount(0);

  await page.goto("/costi");
  const card = page.getByTestId("fixed-cost-month");
  await expect(card).toContainText("Utenze (demo) (da fatture)");
  await expect(
    page.getByTestId(`fixed-cost-row-centre-${centre.data!.id as string}`),
  ).toContainText("100,00");
  await expectPhoneFriendly(page);

  // The old «Centri di costo» URL lands on the section inside Costi fissi, with the switch on.
  await page.goto("/impostazioni/centri-di-costo");
  await expect(page).toHaveURL(/\/costi\/impostazioni#centri-di-costo$/);
  await expect(
    page.getByRole("checkbox", { name: "Conta nei costi fissi: Utenze (demo)" }),
  ).toBeChecked();
  await expectPhoneFriendly(page);
});
