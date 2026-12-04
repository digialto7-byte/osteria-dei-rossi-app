"use client";

import { createContext, useContext, useState, type ReactNode } from "react";
import { GoLink, HOME_PANEL, PanelTitle } from "@/components/home/home-panel";
import { Icon, type IconName } from "@/components/icons";
import { Button } from "@/components/ui";
import { t } from "@/lib/i18n";

export const ROW_LINK =
  "flex min-h-tap items-center justify-between gap-3 py-2.5 transition-colors hover:bg-sunk";

/**
 * Whether tiles start open. False in the app (M25b: every tile starts collapsed, on every width). The component tests that are about the
 * content of a tile's body render it open through this provider, so they do not depend on a click.
 */
export const TileDefaultOpen = createContext(false);

/**
 * One tile of the owner dashboard (plan §3.4), in Home's one card style (founder 2026-12-03): an icon and the heading, the one-line headline,
 * a «Dettagli ▾» disclosure and ONE → go button (its full words, e.g. «Apri pagamenti», in its aria-label; 44 px) to the screen that acts on
 * it. It is not one big link, because tiles hold lists with links of their own. It is not a `Card`, so the page keeps its two-Card limit.
 *
 * A tile with a `headline` is compact: the body (`children`: lists, tables, charts) is rendered only while open, so a closed tile's links are
 * not in the accessibility tree. An `empty` tile (nothing to show) prints no «Nessun…» line: just its title, «Dettagli ▾» (which opens the
 * explanation the tile renders as its body) and its go button. A tile without a headline (the "In arrivo" tile) shows its content as always.
 */
export function Tile({
  tileKey,
  title,
  icon = "chart",
  href,
  linkLabel,
  headline,
  empty = false,
  children,
}: {
  tileKey: string;
  title: string;
  icon?: IconName;
  href?: string;
  linkLabel?: string;
  headline?: string | null;
  /** Nothing to show: the explanation stays behind «Dettagli». */
  empty?: boolean;
  children?: ReactNode;
}) {
  const headingId = `tile-${tileKey}-title`;
  const bodyId = `tile-${tileKey}-body`;
  const [open, setOpen] = useState(useContext(TileDefaultOpen));
  const compact = typeof headline === "string" || empty;
  const go = href && linkLabel ? { href, label: linkLabel } : null;
  return (
    <section data-tile={tileKey} aria-labelledby={headingId} className={`reveal ${HOME_PANEL}`}>
      <PanelTitle id={headingId} icon={icon}>
        {title}
      </PanelTitle>
      {compact && !empty && (
        <p data-headline className="num">
          {headline}
        </p>
      )}
      {!compact && children}
      {go || compact ? (
        <div className="mt-auto flex items-center justify-between gap-x-4">
          {compact ? (
            <Button
              variant="quiet"
              aria-expanded={open}
              aria-controls={bodyId}
              aria-describedby={headingId}
              onClick={() => setOpen((value) => !value)}
            >
              <span className="inline-flex items-center gap-1">
                {t("dashboard.details")}
                <Icon
                  name="chevronDown"
                  className={`size-4 transition-transform ${open ? "rotate-180" : ""}`}
                />
              </span>
            </Button>
          ) : (
            <span />
          )}
          {go && <GoLink href={go.href} label={go.label} />}
        </div>
      ) : null}
      {compact && open && (
        <div id={bodyId} className="flex flex-col gap-3">
          {children}
        </div>
      )}
    </section>
  );
}
