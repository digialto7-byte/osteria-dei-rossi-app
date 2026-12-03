"use client";

import { TenantSwitcher } from "@/components/nav/tenant-switcher";
import { t } from "@/lib/i18n";

/**
 * The signed-in person's own name in the header band, on every signed-in screen of a phone (QW6, ADR-041): a shared
 * kitchen phone shows who is signed in. "Esci" moved to the bottom of the ☰ drawer (founder 2026-12-03; MenuDrawer). The laptop sidebar keeps its
 * own (`lg:hidden` here). The name is passed in by the shell once /api/me has answered, so the server-rendered shell holds none.
 * A login with several venues also gets the venue switcher here (SP2 S10; it renders nothing for one venue). The tap asks the page's leave guard first (the comanda, with dishes not sent). The logout is the one `LogoutButton` uses; the pending-operations line is in the band ink.
 */
export function AccountControl({
  name,
  consoleUrl = null,
}: {
  name: string;
  /** SP3 step 19 (UX C6): the console's home, passed by the shell only for the role admin with CONSOLE_HOST set. */
  consoleUrl?: string | null;
}) {
  return (
    <div
      data-slot="account-control"
      className="ml-auto flex min-w-0 flex-wrap items-center justify-end gap-x-3 lg:hidden"
    >
      <span className="min-w-0 truncate text-sm text-band-ink">{name}</span>
      <TenantSwitcher tone="band" />
      {consoleUrl !== null && (
        <a
          href={consoleUrl}
          className="inline-flex min-h-tap items-center text-sm font-bold text-band-ink underline underline-offset-4 focus-visible:outline-band-ink"
        >
          {t("nav.backToConsole")}
        </a>
      )}
    </div>
  );
}
