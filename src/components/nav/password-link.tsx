"use client";

import Link from "next/link";
import { Icon } from "@/components/icons";
import { usePasswordStatus } from "@/components/use-password-status";
import { passwordLinkKey } from "@/lib/auth/password-view";
import { t } from "@/lib/i18n";

/**
 * The password link next to «Esci» (founder 2026-12-03: it left the account card of Home). The shell shows it to the owner and the admin
 * only, like GET /api/me/password. With `live`, it reads that claims-only status once it is shown and says «Imposta una password» (a link
 * session) or «Cambia password» (a password session), as the account card did; until then, or without `live`, «Imposta o cambia password».
 */
export function PasswordLink({ className, live = false }: { className: string; live?: boolean }) {
  const status = usePasswordStatus(live);
  const label =
    status.status === "ok" ? t(passwordLinkKey(status.data.signInMethod)) : t("nav.password");
  return (
    <Link href="/password" className={className}>
      <Icon name="key" className="size-4" />
      {label}
    </Link>
  );
}

/** Who gets the link: the roles /api/me/password answers. */
export const showsPasswordLink = (role: string) => role === "owner" || role === "admin";
