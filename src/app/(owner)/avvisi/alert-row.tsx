import Link from "next/link";
import { Icon, alertIcon } from "@/components/icons";
import { Badge, Button, LedgerRow, linkClass } from "@/components/ui";
import { ackLine, alertMeta, severityView } from "@/lib/alerts/alert-view";
import { t } from "@/lib/i18n";
import type { AlertItem } from "@/server/alerts/list";

/** One alert: severity word, the rendered title and body, when, and "Ho visto" or who saw it. A link ("Apri") shows when the server gave one. */
export function AlertRow({
  alert,
  busy,
  onAcknowledge,
  withIcon = false,
}: {
  alert: AlertItem;
  busy: boolean;
  onAcknowledge: (id: string) => void;
  /** Home's «Notifiche» box (founder 2026-12-03): an icon per alert kind before the severity word. */
  withIcon?: boolean;
}) {
  const severity = severityView(alert.severity);
  const titleId = `alert-title-${alert.id}`;
  return (
    <LedgerRow className="flex flex-col gap-1.5 py-3">
      {withIcon ? (
        <span className="flex items-center gap-2">
          <Icon name={alertIcon(alert.kind)} className="size-5 text-accent-ink" />
          <Badge tone={severity.tone}>{severity.label}</Badge>
        </span>
      ) : (
        <Badge tone={severity.tone}>{severity.label}</Badge>
      )}
      <p id={titleId} className="font-bold [overflow-wrap:anywhere]">
        {alert.title}
      </p>
      <p className="[overflow-wrap:anywhere]">{alert.body}</p>
      <p className="num text-sm text-ink-muted">{alertMeta(alert.createdAt)}</p>
      {alert.href ? (
        <p>
          <Link href={alert.href} className={linkClass} aria-describedby={titleId}>
            {t("alerts.open")}
          </Link>
        </p>
      ) : null}
      {alert.acknowledged ? (
        <p className="num text-sm text-ink-muted">{ackLine(alert.acknowledged)}</p>
      ) : (
        <div>
          <Button
            variant="secondary"
            disabled={busy}
            aria-describedby={titleId}
            onClick={() => onAcknowledge(alert.id)}
          >
            {t("alerts.ack.button")}
          </Button>
        </div>
      )}
    </LedgerRow>
  );
}
