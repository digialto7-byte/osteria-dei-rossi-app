import Link from "next/link";
import type { ReactNode } from "react";
import { Icon, type IconName } from "@/components/icons";

/**
 * The one card style of Home, top to bottom (founder 2026-12-03): Notifiche, Da fare, the Andamento tiles and Primi passi all use it.
 * Not a `Card` (no shadow), so the page keeps its two-Card limit.
 */
export const HOME_PANEL =
  "flex min-w-0 flex-col gap-3 rounded-card border border-rule bg-surface p-4";

/** A panel's heading row: a small icon in the accent ink, then the title. */
export function PanelTitle({
  id,
  icon,
  children,
}: {
  id: string;
  icon: IconName;
  children: ReactNode;
}) {
  return (
    <h2
      id={id}
      className="flex items-center gap-2 text-[1.125rem] leading-tight font-bold text-ink"
    >
      <Icon name={icon} className="size-5 text-accent-ink" />
      <span className="min-w-0 [overflow-wrap:anywhere]">{children}</span>
    </h2>
  );
}

/** The → go button: 44 px, the full words in `aria-label` (e.g. «Apri pagamenti»). Replaces the text links of the tiles. */
export function GoLink({
  href,
  label,
  describedBy,
}: {
  href: string;
  label: string;
  describedBy?: string;
}) {
  return (
    <Link
      href={href}
      aria-label={label}
      aria-describedby={describedBy}
      className="inline-flex min-h-tap min-w-tap items-center justify-center rounded-full border border-rule text-accent-ink transition-colors hover:bg-sunk"
    >
      <Icon name="arrowRight" />
    </Link>
  );
}

/** A plain section label above a group of panels (no display face, no sub-heading style). */
export function SectionLabel({ id, children }: { id?: string; children: ReactNode }) {
  return (
    <h2 id={id} className="text-sm font-bold tracking-[0.06em] text-ink-muted uppercase">
      {children}
    </h2>
  );
}
