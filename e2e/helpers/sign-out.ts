import { expect, type Page } from "@playwright/test";

/**
 * «Esci» as a person taps it. On a phone it is at the bottom of the ☰ drawer (menu drawer, founder 2026-12-03): open the menu first.
 * On a laptop the sidebar has its own «Esci» and the menu button is hidden, so it is clicked directly.
 */
export async function tapEsci(page: Page): Promise<void> {
  const menu = page.getByRole("button", { name: "Apri il menu", exact: true });
  const sidebarEsci = page.getByRole("button", { name: "Esci", exact: true });
  // The shell renders both only once /api/me has answered: wait for one of them before choosing a branch.
  await expect(menu.or(sidebarEsci).first()).toBeVisible();
  if (await menu.isVisible()) {
    await menu.click();
    await page
      .getByRole("dialog", { name: "Menu", exact: true })
      .getByRole("button", { name: "Esci", exact: true })
      .click();
    return;
  }
  await sidebarEsci.click();
}
