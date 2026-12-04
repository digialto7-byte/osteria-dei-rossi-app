import Link from "next/link";
import { Icon } from "@/components/icons";
import { t } from "@/lib/i18n";

/**
 * «Imposta o cambia password» next to «Esci» (founder 2026-12-03: it left the account card of Home). The shell shows it to the owner and
 * the admin only, like GET /api/me/password; /password itself says whether a password is set. No request of its own.
 */
export function PasswordLink({ className }: { className: string }) {
  return (
    <Link href="/password" className={className}>
      <Icon name="key" className="size-4" />
      {t("nav.password")}
    </Link>
  );
}

/** Who gets the link: the roles /api/me/password answers. */
export const showsPasswordLink = (role: string) => role === "owner" || role === "admin";
