import type {
  ButtonHTMLAttributes,
  HTMLAttributes,
  InputHTMLAttributes,
  LiHTMLAttributes,
  Ref,
  ReactNode,
  SelectHTMLAttributes,
} from "react";
import Link from "next/link";
import { useId } from "react";
import { t } from "@/lib/i18n";
import { InfoTip } from "@/components/info-tip";

// Small presentational building blocks for the phone-first screens, in the Osteria Dei Rossi
// house style (docs/design/ui-foundation.md): every control is at least 44 px tall (the `tap`
// spacing token) and labelled. Colours come only from the tokens in globals.css.

const control =
  "min-h-tap w-full rounded-lg border border-rule-strong bg-surface px-3 text-base text-ink " +
  "shadow-[inset_0_1px_2px_rgb(0_0_0/0.05)] transition-colors duration-150 " +
  "hover:border-ink-muted disabled:cursor-not-allowed disabled:opacity-60";

/** For links set as text (back links, the signed document link). */
export const linkClass =
  "inline-flex min-h-tap items-center gap-1 font-bold text-accent-ink underline decoration-1 " +
  "underline-offset-4 transition-colors hover:decoration-2";

/** A link that looks like the primary button, for navigation that is the action that moves the work forward. */
export const primaryLinkClass =
  "inline-flex min-h-tap min-w-tap items-center justify-center rounded-lg bg-accent px-4 text-base " +
  "font-bold tracking-[0.01em] text-on-accent shadow-[0_1px_0_rgb(0_0_0/0.18)] transition-colors " +
  "hover:bg-accent-hover";

export function Field({
  label,
  hint,
  hintAsTip = false,
  children,
}: {
  label: string;
  hint?: string;
  /** Show the hint behind an «i» (InfoTip) instead of under the field. */
  hintAsTip?: boolean;
  children: ReactNode;
}) {
  const field = (
    <label className="flex flex-col gap-1.5">
      <span className="text-[0.9375rem] font-bold text-ink">{label}</span>
      {children}
      {hint && !hintAsTip && <span className="text-sm leading-snug text-ink-muted">{hint}</span>}
    </label>
  );
  if (!hint || !hintAsTip) return field;
  return (
    <div className="flex flex-col gap-1">
      {field}
      <InfoTip>
        <span className="text-sm leading-snug">{hint}</span>
      </InfoTip>
    </div>
  );
}

export function TextInput(
  props: InputHTMLAttributes<HTMLInputElement> & { ref?: Ref<HTMLInputElement> },
) {
  return <input {...props} className={control} />;
}

export function Select(props: SelectHTMLAttributes<HTMLSelectElement>) {
  return (
    <span className="relative flex">
      <select {...props} className={`${control} appearance-none pr-10`} />
      {/* A drawn chevron: no image, so nothing extra for the CSP to allow. */}
      <span
        aria-hidden="true"
        className="pointer-events-none absolute top-1/2 right-4 size-2.5 -translate-y-3/4 rotate-45 border-r-2 border-b-2 border-ink-muted"
      />
    </span>
  );
}

/**
 * A file input with an Italian face. The browser's own picker button ("Choose File / No file
 * chosen") cannot be translated, so the real input sits transparent over a drawn button: taps
 * and clicks reach it, it keeps its label (use inside `Field`), and `setInputFiles` and the
 * accessible name are unchanged. The drawn button and the status line are `aria-hidden` so they
 * do not join the label; the status reaches assistive tech as the input's description.
 */
export function FilePicker({
  buttonLabel = t("file.choose"),
  fileName,
  ...props
}: Omit<InputHTMLAttributes<HTMLInputElement>, "type" | "className"> & {
  buttonLabel?: string;
  fileName: string | null | undefined;
}) {
  const statusId = useId();
  // The input covers the wrapper's border box too (inset by minus the border width), so it is
  // as tall as the drawn 44 px button, which e2e/helpers/session.ts measures.
  return (
    <span className="flex flex-wrap items-center gap-x-3 gap-y-2">
      <span
        className={
          "relative inline-flex min-h-tap shrink-0 items-center rounded-lg border-[1.5px] border-ink " +
          "bg-surface px-4 font-bold text-ink transition-colors duration-150 " +
          "has-[:hover]:bg-sunk has-[:focus-visible]:outline-3 has-[:focus-visible]:outline-offset-2 " +
          "has-[:focus-visible]:outline-focus has-[:focus-visible]:outline-solid"
        }
      >
        <span aria-hidden="true">{buttonLabel}</span>
        <input
          type="file"
          {...props}
          aria-describedby={[props["aria-describedby"], statusId].filter(Boolean).join(" ")}
          className="absolute inset-[-1.5px] cursor-pointer opacity-0"
        />
      </span>
      <span
        id={statusId}
        aria-hidden="true"
        className={
          "min-w-0 [overflow-wrap:anywhere] " +
          (fileName ? "rounded-lg bg-sunk px-3 py-1.5 text-ink" : "text-ink-muted")
        }
      >
        {fileName ? t("file.chosen", { name: fileName }) : t("file.none")}
      </span>
    </span>
  );
}

export function Checkbox({
  label,
  ...props
}: InputHTMLAttributes<HTMLInputElement> & { label: string; ref?: Ref<HTMLInputElement> }) {
  return (
    <label className="flex min-h-tap cursor-pointer items-center gap-3 self-start">
      <input type="checkbox" {...props} className="size-5 accent-accent" />
      <span>{label}</span>
    </label>
  );
}

type Variant = "primary" | "secondary" | "selected" | "quiet" | "danger";
const VARIANTS: Record<Variant, string> = {
  primary:
    "bg-accent text-on-accent font-bold tracking-[0.01em] " +
    "shadow-[0_1px_0_rgb(0_0_0/0.18),inset_0_1px_0_rgb(255_255_255/0.10)] hover:bg-accent-hover",
  // `data-on="true"` (a toggle that is on, e.g. "Conto richiesto") keeps the sunk fill; no other button sets it.
  secondary:
    "border-[1.5px] border-ink bg-surface text-ink font-bold hover:bg-sunk data-[on=true]:bg-sunk",
  // A picked option in a set of buttons (aria-pressed): filled in ink, not the action green (costi-design-system §10.3). Same border and
  // size as secondary, so picking does not move anything.
  selected: "border-[1.5px] border-ink bg-ink text-paper font-bold",
  quiet: "text-accent-ink font-bold underline-offset-4 hover:bg-sunk hover:underline",
  // danger text on danger-bg is a tested contrast pair; a destructive action that is still reversible-looking (Rimuovi).
  danger: "border-[1.5px] border-danger bg-danger-bg text-danger font-bold",
};

export function Button({
  variant = "primary",
  comfort = false,
  ...props
}: ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: Variant;
  /** The larger tap target (`min-h-tap-comfort`) for the waiter's busiest controls. */
  comfort?: boolean;
  ref?: Ref<HTMLButtonElement>;
}) {
  return (
    <button
      type="button"
      {...props}
      className={
        `inline-flex ${comfort ? "min-h-tap-comfort" : "min-h-tap"} min-w-tap items-center justify-center rounded-lg px-4 text-base ` +
        "transition-[background-color,transform] duration-150 active:translate-y-px " +
        `disabled:cursor-not-allowed disabled:opacity-60 disabled:active:translate-y-0 aria-disabled:cursor-not-allowed aria-disabled:opacity-60 aria-disabled:active:translate-y-0 ${VARIANTS[variant]}`
      }
    />
  );
}

const NOTE =
  "rounded-lg border-l-4 px-4 py-3 leading-snug [overflow-wrap:anywhere] motion-safe:animate-rise";

/** The house notice in its warning tone, for lists of notes that are not alerts. */
export const warningNoteClass = `${NOTE} border-warning bg-warning-bg text-warning`;

/** The house notice in its danger tone, for an alert that holds more than one line (a sentence and a list). */
export const dangerNoteClass = `${NOTE} border-danger bg-danger-bg text-danger`;

/** The house notice in its info tone: something is missing or inherited, said in words, never by colour alone. */
export function InfoNotice({ children, className = "", ...props }: HTMLAttributes<HTMLDivElement>) {
  return (
    <div
      {...props}
      role="status"
      className={`${NOTE} border-info bg-info-bg text-info ${className}`}
    >
      {children}
    </div>
  );
}

export function ErrorAlert({ message }: { message: string | null }) {
  if (!message) return null;
  return (
    <p role="alert" className={dangerNoteClass}>
      {message}
    </p>
  );
}

/** A success confirmation; the caller sets `role="status"` when it should be announced. */
export function SuccessNote({ children, role }: { children: ReactNode; role?: "status" }) {
  return (
    <p role={role} className={`${NOTE} border-success bg-success-bg text-success`}>
      {children}
    </p>
  );
}

export function Heading({ children }: { children: ReactNode }) {
  return (
    <h1
      className={
        "font-display text-[2.125rem] leading-[1.08] font-semibold tracking-[-0.01em] text-balance [overflow-wrap:anywhere] " +
        "text-ink after:mt-3 after:block after:h-0.5 after:w-12 after:bg-gold"
      }
    >
      {children}
    </h1>
  );
}

export function SubHeading({
  children,
  className,
  ...props
}: HTMLAttributes<HTMLHeadingElement> & { ref?: Ref<HTMLHeadingElement> }) {
  return (
    <h2
      {...props}
      className={`font-display text-[1.5rem] leading-tight font-semibold text-ink${className ? ` ${className}` : ""}`}
    >
      {children}
    </h2>
  );
}

/**
 * A raised sheet on the page, for a form or a group of facts. `edge` adds the Coral rule across the top, like the edge of a printed menu
 * (the sign-in card); the card then clips it to its rounded corners.
 */
export function Card({
  children,
  className = "",
  edge = false,
  ...props
}: HTMLAttributes<HTMLDivElement> & { edge?: boolean }) {
  return (
    <div
      {...props}
      className={`${edge ? "relative overflow-hidden " : ""}rounded-card border border-rule bg-surface p-4 shadow-[0_1px_0_rgb(0_0_0/0.03),0_8px_24px_-16px_rgb(0_0_0/0.25)] ${className}`}
    >
      {edge && <span aria-hidden="true" className="absolute inset-x-0 top-0 h-1 bg-gold" />}
      {children}
    </div>
  );
}

/** A list ruled like a ledger: hairlines between rows, rows rising in one after the other. */
export function LedgerList({ children }: { children: ReactNode }) {
  return <ul className="ledger flex flex-col border-y border-rule">{children}</ul>;
}

type LedgerRowBase = Omit<LiHTMLAttributes<HTMLLIElement>, "title" | "children">;

/**
 * A ledger row is either free-form (`children`, for rows with their own layout) or a title with an optional meta line and an optional
 * trailing slot, an amount or a badge (costi-design-system §10.3). With `href` the whole row is one link, at least 44 px tall. The DOM order is the reading
 * order: title, meta, trailing.
 */
export type LedgerRowProps = LedgerRowBase &
  (
    | { children?: ReactNode; title?: never; meta?: never; trailing?: never; href?: never }
    | { title: ReactNode; meta?: ReactNode; trailing?: ReactNode; href?: string; children?: never }
  );

const LEDGER_LINK =
  "flex min-h-tap items-center justify-between gap-3 py-2.5 transition-colors hover:bg-sunk";
const LEDGER_PLAIN = "flex items-center justify-between gap-3 py-2.5";

export function LedgerRow({
  children,
  className = "",
  title,
  meta,
  trailing,
  href,
  ...props
}: LedgerRowProps) {
  const body =
    title === undefined ? (
      children
    ) : (
      <>
        <span className="flex min-w-0 flex-col">
          <span data-ledger-title="" className="font-bold [overflow-wrap:anywhere]">
            {title}
          </span>
          {meta !== undefined && (
            <span data-ledger-meta="" className="text-ink-muted [overflow-wrap:anywhere]">
              {meta}
            </span>
          )}
        </span>
        {trailing !== undefined && (
          <span data-ledger-trailing="" className="shrink-0">
            {trailing}
          </span>
        )}
      </>
    );
  return (
    <li {...props} className={`border-b border-rule last:border-b-0 ${className}`}>
      {title === undefined ? (
        body
      ) : href === undefined ? (
        <div className={LEDGER_PLAIN}>{body}</div>
      ) : (
        <Link href={href} className={LEDGER_LINK}>
          {body}
        </Link>
      )}
    </li>
  );
}

export type BadgeTone = "neutral" | "info" | "warning" | "success" | "danger" | "highlight";

// Text and background are token pairs tested for AA in both themes (tests/lib/design).
const BADGE_TONE: Record<BadgeTone, { badge: string; dot: string }> = {
  neutral: { badge: "bg-sunk text-ink-muted", dot: "bg-ink-muted" },
  info: { badge: "bg-info-bg text-info", dot: "bg-info" },
  warning: { badge: "bg-warning-bg text-warning", dot: "bg-warning" },
  success: { badge: "bg-success-bg text-success", dot: "bg-success" },
  danger: { badge: "bg-danger-bg text-danger", dot: "bg-danger" },
  // Coral fill with Charcoal text (an AA pair): a recommendation, such as "Consigliato" on a dish.
  highlight: { badge: "bg-highlight text-on-highlight", dot: "bg-on-highlight" },
};

/**
 * A pill with a dot and a word. The tone is a reinforcement only: the word always says it, so a
 * status never rests on colour alone (ui-foundation §2).
 */
export function Badge({
  tone,
  children,
  className = "",
  ...props
}: HTMLAttributes<HTMLSpanElement> & { tone: BadgeTone }) {
  const classes = BADGE_TONE[tone];
  return (
    <span
      {...props}
      data-tone={tone}
      className={`inline-flex items-center gap-1.5 self-start rounded-full px-2.5 py-0.5 text-sm font-bold ${classes.badge} ${className}`}
    >
      <span aria-hidden="true" className={`size-1.5 shrink-0 rounded-full ${classes.dot}`} />
      {children}
    </span>
  );
}

/** The quiet "loading" and "empty" lines of a screen. */
export function Muted({ children }: { children: ReactNode }) {
  return <p className="text-ink-muted">{children}</p>;
}
