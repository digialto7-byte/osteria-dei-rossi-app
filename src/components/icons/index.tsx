import type { ReactNode, SVGProps } from "react";

/**
 * The app's small icon set (Home redesign, founder 2026-12-03): 24×24 stroke icons drawn in `currentColor`, always decorative
 * (`aria-hidden`), so the text or the `aria-label` next to them carries the meaning. Inline SVG, no npm dependency.
 */
export type IconName =
  | "bell"
  | "tag"
  | "clock"
  | "euro"
  | "box"
  | "chef"
  | "lock"
  | "receipt"
  | "calendar"
  | "checkClipboard"
  | "flame"
  | "chart"
  | "plate"
  | "percent"
  | "trash"
  | "megaphone"
  | "list"
  | "building"
  | "sparkle"
  | "users"
  | "scale"
  | "arrowRight"
  | "chevronDown"
  | "key";

const PATHS: Record<IconName, ReactNode> = {
  bell: (
    <>
      <path d="M6 16V11a6 6 0 0 1 12 0v5l1.5 2h-15Z" />
      <path d="M10 20.5a2 2 0 0 0 4 0" />
    </>
  ),
  tag: (
    <>
      <path d="M3.5 12.5V4.5a1 1 0 0 1 1-1h8l8 8-9 9Z" />
      <circle cx="8.5" cy="8.5" r="1.5" />
    </>
  ),
  clock: (
    <>
      <circle cx="12" cy="12" r="8.5" />
      <path d="M12 7.5V12l3 2" />
    </>
  ),
  euro: (
    <>
      <path d="M17 6.5A7 7 0 1 0 17 17.5" />
      <path d="M4.5 10.5h9M4.5 13.5h9" />
    </>
  ),
  box: (
    <>
      <path d="M3.5 7.5 12 3.5l8.5 4v9L12 20.5l-8.5-4Z" />
      <path d="M3.5 7.5 12 11.5l8.5-4M12 11.5v9" />
    </>
  ),
  chef: (
    <>
      <path d="M7 14.5a4 4 0 1 1 1.5-7.7 4 4 0 0 1 7 0A4 4 0 1 1 17 14.5v5H7Z" />
      <path d="M7 16.5h10" />
    </>
  ),
  lock: (
    <>
      <rect x="5" y="10.5" width="14" height="10" rx="1.5" />
      <path d="M8 10.5V7.5a4 4 0 0 1 8 0v3" />
    </>
  ),
  receipt: (
    <>
      <path d="M6 3.5h12v17l-2-1.5-2 1.5-2-1.5-2 1.5-2-1.5-2 1.5Z" />
      <path d="M9 8.5h6M9 12h6M9 15.5h4" />
    </>
  ),
  calendar: (
    <>
      <rect x="3.5" y="5" width="17" height="15.5" rx="1.5" />
      <path d="M3.5 9.5h17M8 3v4M16 3v4" />
    </>
  ),
  checkClipboard: (
    <>
      <path d="M9 4.5H6.5a1 1 0 0 0-1 1v14a1 1 0 0 0 1 1h11a1 1 0 0 0 1-1v-14a1 1 0 0 0-1-1H15" />
      <rect x="9" y="3" width="6" height="3" rx="1" />
      <path d="m9 13.5 2 2 4-4" />
    </>
  ),
  flame: (
    <path d="M12 20.5a6 6 0 0 0 6-6c0-4-3-6-4.5-10-1 2.5-2 3.5-3.5 4.5C8 10.5 6 12 6 14.5a6 6 0 0 0 6 6Z" />
  ),
  chart: (
    <>
      <path d="M4 20.5h16" />
      <path d="M7 17V12M12 17V7M17 17v-7" />
    </>
  ),
  plate: (
    <>
      <circle cx="12" cy="12" r="8.5" />
      <circle cx="12" cy="12" r="4.5" />
    </>
  ),
  percent: (
    <>
      <path d="m18.5 5.5-13 13" />
      <circle cx="7" cy="7" r="2.5" />
      <circle cx="17" cy="17" r="2.5" />
    </>
  ),
  trash: (
    <>
      <path d="M4.5 6.5h15M9.5 6.5v-2h5v2" />
      <path d="M6.5 6.5 7.5 20.5h9l1-14" />
    </>
  ),
  megaphone: (
    <>
      <path d="M3.5 10v4h3l9 5V5l-9 5Z" />
      <path d="M6.5 14 8 20h2.5" />
      <path d="M19 9.5a3 3 0 0 1 0 5" />
    </>
  ),
  list: (
    <>
      <path d="M9 6.5h11M9 12h11M9 17.5h11" />
      <path d="M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01" />
    </>
  ),
  building: (
    <>
      <path d="M4.5 20.5v-16h10v16M14.5 9.5h5v11" />
      <path d="M3 20.5h18M8 8h3M8 11.5h3M8 15h3" />
    </>
  ),
  sparkle: <path d="M12 3.5 13.8 10.2 20.5 12l-6.7 1.8L12 20.5l-1.8-6.7L3.5 12l6.7-1.8Z" />,
  users: (
    <>
      <circle cx="9" cy="8.5" r="3.5" />
      <path d="M3 19.5a6 6 0 0 1 12 0" />
      <path d="M15.5 5.2a3.5 3.5 0 0 1 0 6.6M17.5 14a6 6 0 0 1 3.5 5.5" />
    </>
  ),
  scale: (
    <>
      <path d="M12 4v16M6 20.5h12M5 7.5h14" />
      <path d="m5 7.5-2.5 6a2.5 2.5 0 0 0 5 0Zm14 0-2.5 6a2.5 2.5 0 0 0 5 0Z" />
    </>
  ),
  arrowRight: <path d="M4.5 12h15M13.5 6l6 6-6 6" />,
  chevronDown: <path d="m6 9 6 6 6-6" />,
  key: (
    <>
      <circle cx="8" cy="15" r="4.5" />
      <path d="m11.2 11.8 8.3-8.3M16.5 6.5l2.5 2.5M14 9l2 2" />
    </>
  ),
};

export function Icon({
  name,
  className = "size-5",
  ...props
}: { name: IconName } & Omit<SVGProps<SVGSVGElement>, "children">) {
  return (
    <svg
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={1.75}
      strokeLinecap="round"
      strokeLinejoin="round"
      {...props}
      className={`shrink-0 ${className}`}
      aria-hidden="true"
      focusable="false"
      data-icon={name}
    >
      {PATHS[name]}
    </svg>
  );
}

/** The icon of an alert kind (price, scadenza, payment, stock, prep…); a bell for anything else. */
export function alertIcon(kind: string): IconName {
  if (kind.includes("price") || kind.includes("cost")) return "tag";
  if (kind.includes("expir") || kind.includes("use_by")) return "clock";
  if (kind.startsWith("payable")) return "euro";
  if (kind.startsWith("prep")) return "chef";
  if (kind.includes("stock") || kind.startsWith("purchase") || kind.includes("short")) return "box";
  if (kind.startsWith("device")) return "lock";
  return "bell";
}
