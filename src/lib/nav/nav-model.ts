import type { AppRole } from "@/lib/api/with-api";
import type { FeatureKey } from "@/lib/entitlements/features";
import { canReadAlerts } from "@/lib/alerts/alert-view";
import { canProduce } from "@/lib/batches/batch-view";
import { canReadAudit } from "@/lib/counts/count-view";
import { canReadCosts, canReadMargins } from "@/lib/costing/cost-view";
import { canReadKitchen } from "@/lib/kitchen/kitchen-view";
import { canReadInvoices } from "@/lib/invoices/invoice-access";
import { canCloseDay } from "@/lib/day-close/day-close-view";
import { canEditMenu } from "@/lib/menu/menu-view";
import { canEditMasterData, canReadMasterData } from "@/lib/master/master-access";
import { canReadPayables } from "@/lib/payables/payable-view";
import { canReadPushList } from "@/lib/push/push-access";
import { canReadRecipes } from "@/lib/recipes/recipe-view";
import { canReadReports } from "@/lib/reports/report-view";
import { canSeeSafety } from "@/lib/safety/safety-view";
import { canReadRules } from "@/lib/rules/rules-view";
import { canManageMfa } from "@/lib/auth/mfa-access";
import { canConfigureTables } from "@/lib/tables/table-view";
import { canManageStaff } from "@/lib/staff-auth/staff-view";
import { canReadStock } from "@/lib/stock/stock-view";
import { canTrace } from "@/lib/trace/trace-access";
import { canUseReservations } from "@/lib/reservations/reservation-access";
import { canUseTables } from "@/lib/tables/table-view";
import type { MessageKey } from "@/lib/i18n";
import { isCurrent } from "./is-current";

// The single source of truth for what each role sees in the app shell (ADR-020, regrouped by ADR-030 in M25b). Pure: no React, no
// fetch. Hiding a link is not authorisation: every API role list and RLS policy stays as it is. No URL moved in M25b: only the
// grouping, the labels "Home" and "Attività" and the new /sicurezza placeholder changed.

// "impostazioni" (home-menu cleanup, founder 2026-11-29) is the seventh group: owner and admin only, so it always lands in the menu
// drawer, before Anagrafica and Registro, and is never a tab of its own.
export type GroupKey =
  "home" | "gestione" | "cucina" | "sala" | "impostazioni" | "anagrafica" | "registro";

export interface Section {
  href: string;
  labelKey: MessageKey;
  group: GroupKey;
  /** Whether the role gets this section. Reuses the screens' own gates. */
  can: (role: string) => boolean;
  /**
   * SP5 (plan §3 point 4): the module this screen belongs to; the section is hidden when `/api/me.features` lacks it. Convenience only: the API
   * (`withApi({ feature })`) and Postgres refuse a switched-off module whatever the menu shows. No key: a core screen, always shown.
   */
  feature?: FeatureKey;
  /** Extra path prefixes that also mark this section as current. */
  match?: readonly string[];
}

export interface NavGroup {
  key: GroupKey;
  labelKey: MessageKey;
  /** Where the group's tab leads: its first section for the role. */
  landing: string;
  sections: Section[];
}

/** A tab of the phone's bar: one group. The groups that do not fit live in the menu drawer (☰), not in a tab. */
export interface PhoneTab {
  key: GroupKey;
  labelKey: MessageKey;
  href: string;
  /** The group this tab stands for. */
  groups: GroupKey[];
}

/** The bar has at most five tabs (ADR-030, as ADR-020 limited it). */
export const MAX_TABS = 5;

const GROUPS: readonly { key: GroupKey; labelKey: MessageKey }[] = [
  { key: "home", labelKey: "nav.group.home" },
  { key: "gestione", labelKey: "nav.group.gestione" },
  { key: "cucina", labelKey: "nav.group.cucina" },
  { key: "sala", labelKey: "nav.group.sala" },
  { key: "impostazioni", labelKey: "nav.group.impostazioni" },
  { key: "anagrafica", labelKey: "nav.group.anagrafica" },
  { key: "registro", labelKey: "nav.group.registro" },
];

const ANY_STAFF = (role: string): boolean =>
  role === "owner" || role === "admin" || role === "chef" || role === "waiter";

// Order inside a group is the order here (the founder's order in Anagrafica and Registro; the screens he did not name go last).
// M19 "Comande" (/cucina) is first in Cucina and is not a focus route: the kitchen screen has no sticky bottom bar of its own, and
// the chef needs the tab bar and "Esci" (ADR-020). The phone row fits 6 pills: tests/lib/nav/nav-model.test.ts fails on a seventh.
const SECTIONS: readonly Section[] = [
  {
    href: "/",
    labelKey: "nav.today",
    group: "home",
    // The waiter lands on /tavoli instead (landingFor), so Home is not one of their sections.
    can: (role) => ANY_STAFF(role) && role !== "waiter",
  },
  { href: "/avvisi", labelKey: "nav.alerts", group: "home", feature: "alerts", can: canReadAlerts },
  // M23: the push list sits in Home, next to the alerts, for the owner, the admin and the chef (Q217).
  {
    href: "/spingere",
    labelKey: "nav.push",
    group: "home",
    feature: "push_forecast",
    can: canReadPushList,
  },
  {
    href: "/fatture",
    labelKey: "nav.invoices",
    group: "gestione",
    feature: "invoices",
    can: canReadInvoices,
  },
  {
    href: "/pagamenti",
    labelKey: "nav.payables",
    group: "gestione",
    feature: "payables",
    can: canReadPayables,
  },
  // «Spesa del mese»: purchases plus fixed costs of a month. In Gestione because Impostazioni and Registro already hold the six sections
  // ADR-030 allows. Same gate as the route (owner and admin, reports).
  {
    href: "/report/spesa",
    labelKey: "nav.monthlySpend",
    group: "gestione",
    feature: "reports",
    can: canReadCosts,
  },
  {
    href: "/cucina",
    labelKey: "nav.tickets",
    group: "cucina",
    feature: "kitchen",
    can: canReadKitchen,
  },
  {
    href: "/produzione",
    labelKey: "nav.production",
    group: "cucina",
    feature: "production",
    can: canProduce,
  },
  {
    href: "/magazzino",
    labelKey: "nav.stock",
    group: "cucina",
    feature: "stock",
    can: canReadStock,
  },
  {
    href: "/riordino",
    labelKey: "nav.reorder",
    group: "cucina",
    feature: "alerts",
    can: canReadRules,
  },
  // Margins in % are the chef's (the owner reads money margins in Report).
  {
    href: "/margini",
    labelKey: "nav.margins",
    group: "cucina",
    feature: "costing",
    can: canReadMargins,
  },
  // P2-2: where a supplier lot went and where a batch or a served plate came from. Last in Cucina: six pills for the chef, the ADR-030 maximum.
  {
    href: "/tracciabilita",
    labelKey: "nav.trace",
    group: "cucina",
    feature: "production",
    can: canTrace,
  },
  { href: "/tavoli", labelKey: "nav.tables", group: "sala", feature: "orders", can: canUseTables },
  // Reservations (A13): the day view of bookings, for the roles that serve the room. The chef has no access (the API answers 403 and the database 42501).
  {
    href: "/prenotazioni",
    labelKey: "nav.reservations",
    group: "sala",
    feature: "reservations",
    can: canUseReservations,
  },
  { href: "/menu", labelKey: "nav.menu", group: "sala", feature: "orders", can: canEditMenu },
  // Home-menu cleanup: the settings screens had no place in the nav (the Claude connection was reachable only from /tavoli/impostazioni).
  // Both are owner and admin only (the pages' own gates). "Dati di prova" is not listed: it exists only while a demo tenant shows the banner.
  {
    href: "/impostazioni/claude",
    labelKey: "nav.claude",
    group: "impostazioni",
    feature: "connector",
    // Mirrors GET /api/connector, whose role list is owner and admin.
    can: (role) => role === "owner" || role === "admin",
  },
  {
    href: "/tavoli/impostazioni",
    labelKey: "nav.tablesSettings",
    group: "impostazioni",
    feature: "orders",
    can: canConfigureTables,
  },
  // Web push (ADR-051): new-reservation notifications on this device. Mirrors POST /api/push/subscription (owner and admin).
  {
    href: "/impostazioni/notifiche",
    labelKey: "nav.notifications",
    group: "impostazioni",
    can: (role) => role === "owner" || role === "admin",
  },
  // Founder 2026-12-03: Personale and Dispositivi left Home and live here (they were Home cards and Anagrafica's Personale).
  {
    href: "/personale",
    labelKey: "nav.staff",
    group: "impostazioni",
    can: canManageStaff,
  },
  {
    href: "/dispositivi",
    labelKey: "nav.devices",
    group: "impostazioni",
    can: canManageStaff,
  },
  // Fixed costs (founder 2026-12-02): reachable before only from Registro › Costi. The page's own gate (canReadCosts), so it follows when that widens.
  {
    href: "/costi/impostazioni",
    labelKey: "nav.fixedCosts",
    group: "impostazioni",
    feature: "costing",
    can: canReadCosts,
  },
  {
    href: "/anagrafiche/ubicazioni",
    labelKey: "nav.locations",
    group: "anagrafica",
    feature: "stock",
    can: canEditMasterData,
  },
  // Cost centres: no item of their own since 2026-12-03 (founder): a section of Costi fissi (/costi/impostazioni); the old URL redirects there.
  { href: "/ricette", labelKey: "nav.recipes", group: "anagrafica", can: canReadRecipes },
  {
    href: "/anagrafiche/fornitori",
    labelKey: "nav.suppliers",
    group: "anagrafica",
    // The chef can still open the URL read-only, but it is not part of their daily jobs.
    can: canEditMasterData,
  },
  {
    href: "/anagrafiche/ingredienti",
    labelKey: "nav.ingredients",
    group: "anagrafica",
    // Read-only for the chef (allergens).
    can: canReadMasterData,
  },
  {
    href: "/anagrafiche/importa",
    labelKey: "nav.import",
    group: "anagrafica",
    can: canEditMasterData,
  },
  // M25b: an empty "in arrivo" page, the entry of the future HACCP register (M31). Owner and admin only.
  { href: "/sicurezza", labelKey: "nav.safety", group: "registro", can: canSeeSafety },
  // P2-1 B5: the owner and the admin manage their own second factor and see the other privileged accounts' device counts here.
  { href: "/doppia-verifica", labelKey: "nav.mfa", group: "registro", can: canManageMfa },
  {
    href: "/costi",
    labelKey: "nav.costs",
    group: "registro",
    feature: "costing",
    can: canReadCosts,
  },
  {
    href: "/chiusura",
    labelKey: "nav.dayClose",
    group: "registro",
    feature: "day_close",
    can: canCloseDay,
  },
  {
    href: "/report",
    labelKey: "nav.reports",
    group: "registro",
    feature: "reports",
    can: canReadReports,
  },
  // The change log is "Attività" in the nav so its pill never shares a name with the group "Registro" (Q215).
  { href: "/registro", labelKey: "nav.audit", group: "registro", can: canReadAudit },
];

/**
 * Whether a screen's module is on: `features` is `/api/me.features`. Absent (an old cached reply, a test that does not say) means "show it":
 * the menu is a convenience, never the gate. A screen with no `feature` is core and always shown.
 */
const featureOn = (section: Section, features?: readonly string[]): boolean =>
  !features || !section.feature || features.includes(section.feature);

/**
 * Whether the screen at `href` may be offered given `/api/me.features`. The link is matched to the section with the longest href that is a path-segment
 * prefix of it (query and hash ignored), so /produzione/nuova and /magazzino?azione=spreco follow /produzione and /magazzino; the root "/" matches only itself.
 * A link under no section is always offered.
 */
export function hrefEnabled(href: string, features?: readonly string[]): boolean {
  const path = href.split(/[?#]/, 1)[0] ?? href;
  let best: Section | null = null;
  for (const s of SECTIONS) {
    const hit = path === s.href || (s.href !== "/" && path.startsWith(`${s.href}/`));
    if (hit && (!best || s.href.length > best.href.length)) best = s;
  }
  return !best || featureOn(best, features);
}

/**
 * The groups a role sees, in the fixed group order; groups with no section for the role are dropped. With `features` (SP5), a section whose
 * module is switched off is dropped too, and so is a group left empty.
 */
export function navFor(role: AppRole, features?: readonly string[]): NavGroup[] {
  const groups: NavGroup[] = [];
  for (const group of GROUPS) {
    const sections = SECTIONS.filter(
      (s) => s.group === group.key && s.can(role) && featureOn(s, features),
    );
    const first = sections[0];
    if (first) groups.push({ ...group, landing: first.href, sections });
  }
  return groups;
}

/**
 * The phone's tabs for a list of groups: one per group up to MAX_TABS, else the first four. The rest go to the menu drawer
 * (`drawerGroups`); there is no "Altro" tab any more (founder 2026-12-03).
 */
export function tabsForGroups(groups: NavGroup[]): PhoneTab[] {
  const tab = (g: NavGroup): PhoneTab => ({
    key: g.key,
    labelKey: g.labelKey,
    href: g.landing,
    groups: [g.key],
  });
  return (groups.length <= MAX_TABS ? groups : groups.slice(0, MAX_TABS - 1)).map(tab);
}

/** The groups of `groups` that have no tab (the ones the drawer holds). */
function overflowOf(groups: NavGroup[]): NavGroup[] {
  return groups.length <= MAX_TABS ? [] : groups.slice(MAX_TABS - 1);
}

/** The tabs of the phone's bar for a role. */
export const phoneTabs = (role: AppRole, features?: readonly string[]): PhoneTab[] =>
  tabsForGroups(navFor(role, features));

/** The groups in the menu drawer (and on /altro) for the role: those with no tab; empty when every group has its own tab. */
export function drawerGroups(role: AppRole, features?: readonly string[]): NavGroup[] {
  return overflowOf(navFor(role, features));
}

/** Same as `drawerGroups`; the name /altro's page and its tests use. */
export const overflowGroups = drawerGroups;

const isSectionCurrent = (section: Section, pathname: string): boolean =>
  [section.href, ...(section.match ?? [])].some((href) => isCurrent(pathname, href));

/** The section of the role that `pathname` belongs to, or null (a page outside the role's nav). */
export function currentSection(
  role: AppRole,
  pathname: string,
  features?: readonly string[],
): Section | null {
  for (const group of navFor(role, features)) {
    const found = group.sections.find((s) => isSectionCurrent(s, pathname));
    if (found) return found;
  }
  return null;
}

/** The group of `currentSection`, or null. */
export function currentGroup(
  role: AppRole,
  pathname: string,
  features?: readonly string[],
): GroupKey | null {
  return currentSection(role, pathname, features)?.group ?? null;
}

/** The tab that holds the current page: its group's tab, or null (a drawer group, /altro or a page outside the nav). */
export function currentTab(
  role: AppRole,
  pathname: string,
  features?: readonly string[],
): PhoneTab["key"] | null {
  const group = currentGroup(role, pathname, features);
  if (!group) return null;
  return phoneTabs(role, features).find((tab) => tab.groups.includes(group))?.key ?? null;
}

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
// Screens with their own sticky bottom bar (order sheet, close-count): no shell bar on them.
const FOCUS_ROUTES = [
  new RegExp(`^/tavoli/${UUID}/?$`, "i"),
  /^\/tavoli\/comanda\/?$/,
  new RegExp(`^/magazzino/conteggi/${UUID}/?$`, "i"),
];

/** True for the comanda (`/tavoli/comanda`, and the old `/tavoli/<uuid>`) and `/magazzino/conteggi/<uuid>` (a count in progress). */
export function isFocusRoute(pathname: string): boolean {
  return FOCUS_ROUTES.some((route) => route.test(pathname));
}

/** Where a role starts: the waiter on the tables, everyone else on Home. */
export function landingFor(role: AppRole): "/" | "/tavoli" {
  return role === "waiter" ? "/tavoli" : "/";
}
