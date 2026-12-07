import type { MessageKey } from "@/lib/i18n";
import type { CardKey, SetupKey, SetupStep, TodayCard } from "@/server/today/types";

// What "Oggi" offers each role (plan 3.2): ordered actions, the badge each one gets from /api/today (counts only, no
// money for anyone) and the set-up progress. No money words for the chef. Pure: it only chooses, orders and words things;
// the page shows them.

export interface TodayAction {
  labelKey: MessageKey;
  hintKey: MessageKey;
  href: string;
  /** The one action that moves the work forward; the page draws it as the primary link. */
  primary: boolean;
  /** The /api/today cards that tell its state, most urgent first; none for an action with no count. */
  cards?: readonly CardKey[];
  /** The count that is not a /api/today card: the booking requests, read from GET /api/reservations/pending-count (QW3). */
  counts?: "requests";
}

export interface FirstStep {
  labelKey: MessageKey;
  href: string;
}

const action = (
  labelKey: MessageKey,
  hintKey: MessageKey,
  href: string,
  primary = false,
  cards?: readonly CardKey[],
  counts?: "requests",
): TodayAction => ({
  labelKey,
  hintKey,
  href,
  primary,
  ...(cards && { cards }),
  ...(counts && { counts }),
});

const TICKETS = action("nav.tickets", "today.hint.tickets", "/cucina");
// QW3: for the roles that answer the booking requests (owner, admin); the count comes from /api/reservations/pending-count.
const RESERVATIONS = action(
  "today.reservations",
  "today.hint.reservations",
  "/prenotazioni?filter=da-confermare",
  false,
  undefined,
  "requests",
);
// QW7: the day close was two taps away behind "Altro"; owner and admin (canCloseDay) get it on Home.
const DAY_CLOSE = action("today.dayClose", "today.hint.dayClose", "/chiusura");

// Home-menu cleanup (founder 2026-11-29): owner and admin keep one primary and the three daily rows (bookings, day close, kitchen tickets).
// Payables, costs, tables, menu, import and invoices stay one tap away in the bar and in Altro; no route moved.

// M25b: Home opens with the alert strip, so the owner's "Avvisi" action and the chef's "Cosa preparare" (both led to /avvisi) are gone. The
// strip keeps the "alerts" card's badge through this card-only action, so its wording stays in badgeFor.
export const ALERTS_BADGE_ACTION: TodayAction = action(
  "home.alerts",
  "today.hint.alerts",
  "/avvisi",
  false,
  ["alerts"],
);

// Founder 2026-12-03: «Personale e dispositivi» left Home (it is in the ☰ drawer, Impostazioni), so the admin's one primary is the bookings.
const ADMIN_PRIMARY: TodayAction = { ...RESERVATIONS, primary: true };

const ACTIONS: Record<string, TodayAction[]> = {
  owner: [
    action("today.uploadInvoice", "today.hint.uploadInvoice", "/fatture", true, [
      "invoicesToReview",
    ]),
    RESERVATIONS,
    DAY_CLOSE,
    TICKETS,
  ],
  admin: [ADMIN_PRIMARY, DAY_CLOSE, TICKETS],
  // The chef's list has no money word and no link to a page with amounts.
  chef: [
    action("today.newProduction", "today.hint.newProduction", "/produzione/nuova", true, [
      "batchesUseBy",
    ]),
    TICKETS,
    action("today.dailyCount", "today.hint.dailyCount", "/magazzino/conteggi", false, [
      "countOpen",
    ]),
    action("today.waste", "today.hint.waste", "/magazzino?azione=spreco"),
    action("staffMeal.title", "today.hint.staffMeals", "/produzione/personale"),
  ],
  // The waiter is sent to the tables instead (landingFor in nav-model.ts).
  waiter: [],
};

/** The actions of Oggi for a role, the primary first. Empty for the waiter and for an unknown role. */
export function todayActions(role: string): TodayAction[] {
  return ACTIONS[role] ?? [];
}

// The owner's and admin's checklist for a new venue. Static for now; labels differ from the actions above so that
// every link on the page has a name of its own.
const FIRST_STEPS: FirstStep[] = [
  { labelKey: "nav.locations", href: "/anagrafiche/ubicazioni" },
  { labelKey: "nav.suppliers", href: "/anagrafiche/fornitori" },
  { labelKey: "nav.ingredients", href: "/anagrafiche/ingredienti" },
  // Opening stock step 17: the carico iniziale comes after the ingredients and before the first invoice.
  { labelKey: "today.step.openingStock", href: "/magazzino/avvio" },
  { labelKey: "today.step.invoice", href: "/fatture" },
  { labelKey: "today.step.staff", href: "/personale" },
  { labelKey: "today.step.floor", href: "/tavoli" },
];

/** "Primi passi" for the owner and admin; nothing for the others. */
export function firstSteps(role: string): FirstStep[] {
  return role === "owner" || role === "admin" ? FIRST_STEPS : [];
}

export type BadgeKind = "neutral" | "info" | "warning" | "success" | "danger";

export interface TodayBadge {
  labelKey: MessageKey;
  /** The number for the label's {count}; null for words without one. */
  count: number | null;
  tone: BadgeKind;
}

const BADGE: Record<CardKey, { labelKey: MessageKey; tone: BadgeKind; counted: boolean }> = {
  alerts: { labelKey: "today.badge.alerts", tone: "warning", counted: true },
  invoicesToReview: { labelKey: "today.badge.invoicesToReview", tone: "warning", counted: true },
  payablesOverdue: { labelKey: "today.badge.payablesOverdue", tone: "danger", counted: true },
  payablesUnpaid: { labelKey: "today.badge.payablesUnpaid", tone: "info", counted: true },
  batchesUseBy: { labelKey: "today.badge.batchesUseBy", tone: "warning", counted: true },
  countOpen: { labelKey: "today.badge.countOpen", tone: "info", counted: false },
};

/**
 * The state of one action: its most urgent card with a count, else "Niente da fare". Null when the action has no card
 * or the payload holds none of its cards (still loading, failed, or another role's payload).
 */
export function badgeFor(action: TodayAction, cards: readonly TodayCard[]): TodayBadge | null {
  const present = (action.cards ?? []).flatMap((key) => cards.filter((c) => c.key === key));
  if (present.length === 0) return null;
  const urgent = present.find((c) => c.count > 0);
  if (!urgent) return { labelKey: "today.badge.none", count: null, tone: "neutral" };
  const kind = BADGE[urgent.key];
  const labelKey =
    urgent.key === "alerts" && urgent.more ? "today.badge.alertsMore" : kind.labelKey;
  return { labelKey, count: kind.counted ? urgent.count : null, tone: kind.tone };
}

/**
 * The state of the booking-requests row (QW3) from the number of requests waiting: a warning with the count, "Niente da fare" at 0, and
 * nothing while the number is unknown (still loading, or the read failed: the row stays without a badge).
 */
export function requestsBadge(pending: number | null): TodayBadge | null {
  if (pending === null) return null;
  if (pending === 0) return { labelKey: "today.badge.none", count: null, tone: "neutral" };
  return { labelKey: "today.badge.requests", count: pending, tone: "warning" };
}

export interface StepStatus extends FirstStep {
  /** Null when the server list is not there (loading, failed): the step is shown with no state. */
  done: boolean | null;
}

// Each step is done when all its server keys are.
const STEP_KEYS: Record<string, readonly SetupKey[]> = {
  "/anagrafiche/ubicazioni": ["locations"],
  "/anagrafiche/fornitori": ["suppliers"],
  "/anagrafiche/ingredienti": ["ingredients"],
  "/magazzino/avvio": ["openingStock"],
  "/fatture": ["invoice"],
  "/personale": ["staff", "device"],
  "/tavoli": ["tables", "menu"],
};

/** "Primi passi" with their state from /api/today. Empty for the chef and the waiter. */
export function stepStatuses(role: string, setup: readonly SetupStep[] | null): StepStatus[] {
  return firstSteps(role).map((step) => {
    if (setup === null) return { ...step, done: null };
    const keys = STEP_KEYS[step.href] ?? [];
    return { ...step, done: keys.every((key) => setup.find((s) => s.key === key)?.done === true) };
  });
}

/** How many steps are done, for the «Primi passi · X di N» line. */
export const stepsDoneCount = (steps: readonly StepStatus[]): number =>
  steps.filter((step) => step.done === true).length;

/** True when there are steps and every one is done: the list is then hidden. */
export const allStepsDone = (steps: readonly StepStatus[]): boolean =>
  steps.length > 0 && steps.every((step) => step.done === true);
