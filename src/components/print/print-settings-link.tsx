"use client";

import Link from "next/link";
import { linkClass } from "@/components/ui";
import { useMe } from "@/components/use-me";
import { t } from "@/lib/i18n";
import { canManagePrinting } from "@/lib/printing/settings";

/**
 * «Impostazioni di stampa» on the label pages, for owner and admin only (the Impostazioni group of the menu is full: six links). Hiding it is
 * not authorisation: set_tenant_settings refuses the other roles in Postgres.
 */
export function PrintSettingsLink() {
  const role = useMe().me?.user.role ?? null;
  if (!canManagePrinting(role)) return null;
  return (
    <Link href="/impostazioni/stampa" className={`${linkClass} self-start`} data-print="hide">
      {t("print.settings.link")} ›
    </Link>
  );
}
