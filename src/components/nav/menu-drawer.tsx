"use client";

import { useEffect, useId, useRef, useState, type KeyboardEvent } from "react";
import { useLogout } from "@/components/logout-button";
import { PasswordLink, showsPasswordLink } from "@/components/nav/password-link";
import { NavLink } from "@/components/nav/nav-link";
import { useRequestLeave } from "@/components/nav/leave-guard";
import { SubHeading } from "@/components/ui";
import { t, tn } from "@/lib/i18n";
import type { NavGroup } from "@/lib/nav/nav-model";

const FOCUSABLE = 'a[href], button:not([disabled]), [tabindex]:not([tabindex="-1"])';
const ROW_LINK =
  "flex min-h-tap items-center justify-between gap-3 rounded-lg px-3 py-2.5 transition-colors hover:bg-sunk";

/**
 * The phone's side menu (founder 2026-12-03): a ☰ button at the top-left of the header band opens a drawer with the groups that have no
 * tab (`drawerGroups`: Impostazioni, Anagrafica, Registro for the owner and the admin) and, at the bottom, «Imposta/Cambia password»
 * (owner and admin, founder 2026-12-03) and «Esci». Replaces the «Altro» tab.
 * Modal dialog: focus moves in, Tab stays inside, Esc, the backdrop, the close button and a page change close it, and focus returns to
 * the ☰ button. The button carries aria-expanded and aria-controls; every target is 44 px; the panel is at most 20 rem wide (fits 360 px).
 * Laptops have the sidebar, so the whole control is `lg:hidden`. `pathname` closes the drawer when a link was followed.
 */
export function MenuDrawer({
  groups,
  pathname,
  currentHref,
  role = null,
}: {
  groups: NavGroup[];
  pathname: string;
  currentHref: string | null;
  /** The signed-in role: «Imposta o cambia password» is for the owner and the admin. */
  role?: string | null;
}) {
  const [open, setOpen] = useState(false);
  const [seenPath, setSeenPath] = useState(pathname);
  const panelId = useId();
  const titleId = useId();
  const trigger = useRef<HTMLButtonElement>(null);
  const panel = useRef<HTMLDivElement>(null);
  const closeButton = useRef<HTMLButtonElement>(null);
  const { busy, mine, logout } = useLogout();
  const requestLeave = useRequestLeave();

  // A followed link (a new pathname) closes the drawer; adjusting state while rendering, not in an effect.
  if (seenPath !== pathname) {
    setSeenPath(pathname);
    setOpen(false);
  }

  useEffect(() => {
    if (!open) return;
    const opener = trigger.current;
    closeButton.current?.focus();
    // The page behind must not scroll under the backdrop.
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    return () => {
      document.body.style.overflow = overflow;
      opener?.focus();
    };
  }, [open]);

  function onKeyDown(event: KeyboardEvent<HTMLDivElement>) {
    if (event.key === "Escape") {
      event.stopPropagation();
      setOpen(false);
      return;
    }
    if (event.key !== "Tab") return;
    const items = [...(panel.current?.querySelectorAll<HTMLElement>(FOCUSABLE) ?? [])];
    const first = items[0];
    const last = items[items.length - 1];
    if (!first || !last) return;
    const active = document.activeElement;
    if (event.shiftKey && (active === first || !panel.current?.contains(active))) {
      event.preventDefault();
      last.focus();
    } else if (!event.shiftKey && (active === last || !panel.current?.contains(active))) {
      event.preventDefault();
      first.focus();
    }
  }

  return (
    <div data-slot="menu-drawer" className="lg:hidden">
      <button
        ref={trigger}
        type="button"
        aria-label={t("menu.open")}
        aria-expanded={open}
        aria-controls={panelId}
        onClick={() => setOpen(true)}
        className="inline-flex min-h-tap min-w-tap items-center justify-center rounded-lg border-[1.5px] border-band-ink text-xl text-band-ink focus-visible:outline-band-ink"
      >
        <span aria-hidden="true">☰</span>
      </button>
      <div id={panelId} hidden={!open} className="fixed inset-0 z-50" onKeyDown={onKeyDown}>
        {open && (
          <>
            <div
              data-slot="menu-backdrop"
              aria-hidden="true"
              className="absolute inset-0 bg-ink/50"
              onClick={() => setOpen(false)}
            />
            <div
              ref={panel}
              role="dialog"
              aria-modal="true"
              aria-labelledby={titleId}
              className="absolute inset-y-0 left-0 flex w-[min(20rem,calc(100vw-2.5rem))] flex-col gap-4 overflow-y-auto bg-surface px-3 pt-[max(0.75rem,env(safe-area-inset-top))] pb-[max(0.75rem,env(safe-area-inset-bottom))] shadow-xl"
            >
              <div className="flex items-center justify-between gap-2 px-1">
                <h2 id={titleId} className="text-lg font-bold">
                  {t("menu.title")}
                </h2>
                <button
                  ref={closeButton}
                  type="button"
                  aria-label={t("menu.close")}
                  onClick={() => setOpen(false)}
                  className="inline-flex min-h-tap min-w-tap items-center justify-center rounded-lg border-[1.5px] border-rule text-xl"
                >
                  <span aria-hidden="true">✕</span>
                </button>
              </div>
              {groups.map((group) => (
                <nav
                  key={group.key}
                  aria-labelledby={`${titleId}-${group.key}`}
                  className="flex flex-col gap-1"
                >
                  <SubHeading id={`${titleId}-${group.key}`}>{t(group.labelKey)}</SubHeading>
                  {group.sections.map((section) => (
                    <NavLink
                      key={section.href}
                      href={section.href}
                      aria-current={section.href === currentHref ? "page" : undefined}
                      className={
                        ROW_LINK + (section.href === currentHref ? " bg-sunk font-bold" : "")
                      }
                    >
                      <span>{t(section.labelKey)}</span>
                      <span aria-hidden="true">›</span>
                    </NavLink>
                  ))}
                </nav>
              ))}
              <div className="mt-auto flex flex-col gap-2 border-t border-rule pt-3">
                {role !== null && showsPasswordLink(role) && (
                  <PasswordLink
                    live
                    className="inline-flex min-h-tap w-full items-center justify-center gap-2 rounded-lg px-3 text-base font-bold text-accent-ink underline underline-offset-4"
                  />
                )}
                <button
                  type="button"
                  onClick={() => requestLeave(() => void logout())}
                  className="inline-flex min-h-tap w-full items-center justify-center rounded-lg border-[1.5px] border-ink px-3 text-base font-bold"
                >
                  {t("home.logout")}
                </button>
                {busy && mine > 0 && (
                  <p role="status" className="text-sm text-ink-muted">
                    {tn("sync.logout.pending", mine)}
                  </p>
                )}
              </div>
            </div>
          </>
        )}
      </div>
    </div>
  );
}
