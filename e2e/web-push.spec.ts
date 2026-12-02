import { expect, test } from "@playwright/test";
import { tenantIdOf } from "./helpers/seed-invoice";
import {
  createOwner,
  createStaff,
  requireSupabaseStack,
  signInWithMagicLink,
} from "./helpers/session";

requireSupabaseStack();

// Web push PR B (ADR-051): Impostazioni › Notifiche opens for the owner with its card, and the chef cannot save a browser. A real subscription needs
// a push service, so the subscribe round trip is covered by Vitest (tests/app/api/push). Fake data only.
test("the owner opens Impostazioni › Notifiche; the chef cannot save a browser", async ({
  page,
}) => {
  await signInWithMagicLink(page, createOwner());
  await page.goto("/impostazioni/notifiche");
  await expect(page.getByRole("heading", { name: "Notifiche", level: 1 })).toBeVisible();
  const card = page.getByTestId("web-push-card");
  await expect(card).toBeVisible();
  await expect(card).not.toHaveAttribute("data-support", "loading");

  const tenantId = await tenantIdOf(page);
  await page.context().clearCookies();
  await signInWithMagicLink(page, await createStaff(tenantId, "chef"));
  const refused = await page.request.post("/api/push/subscription", {
    data: {
      endpoint: "https://fcm.googleapis.com/fcm/send/e2e-fake",
      keys: { p256dh: `B${"A".repeat(86)}`, auth: "A".repeat(22) },
    },
  });
  expect(refused.status()).toBe(403);
});
