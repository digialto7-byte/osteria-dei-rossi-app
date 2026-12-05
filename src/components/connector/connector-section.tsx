"use client";

import { Badge, Button, Card, Checkbox, ErrorAlert, Muted, SubHeading } from "@/components/ui";
import { grantStatus, sortGrants } from "@/lib/connector/connector-view";
import { t } from "@/lib/i18n";
import { formatDateTime } from "@/lib/time/format";
import type { ConnectorState } from "@/server/connector/output";
import { InfoTip } from "@/components/info-tip";

/**
 * Impostazioni › «Collegamento a Claude» (MCP plan §6 and §8): the venue's switch, the connections made on the consent page with «Revoca», and how
 * to add Costì to Claude. Every value comes from GET /api/connector; the switch and «Revoca» are POSTs the page makes (rule 6).
 */
export function ConnectorSection({
  state,
  busy,
  error,
  onToggle,
  onRevoke,
}: {
  state: ConnectorState;
  busy: boolean;
  error: string | null;
  onToggle: (enabled: boolean) => void;
  onRevoke: (grantId: string) => void;
}) {
  const grants = sortGrants(state.grants);
  return (
    <div className="flex flex-col gap-4">
      <Card role="group" aria-label={t("connector.switch.title")} className="flex flex-col gap-3">
        <SubHeading>{t("connector.switch.title")}</SubHeading>
        <InfoTip>{t("connector.intro")}</InfoTip>
        <Checkbox
          name="connectorEnabled"
          label={t("connector.switch.label")}
          checked={state.enabled}
          disabled={busy}
          onChange={(event) => onToggle(event.target.checked)}
        />
        <p>{t("connector.reads")}</p>
        <p>{t("connector.never")}</p>
        <ErrorAlert message={error} />
      </Card>

      <Card role="group" aria-label={t("connector.grants.title")} className="flex flex-col gap-3">
        <SubHeading>{t("connector.grants.title")}</SubHeading>
        {grants.length === 0 ? (
          <Muted>{t("connector.grants.empty")}</Muted>
        ) : (
          <ul className="flex flex-col gap-3">
            {grants.map((grant) => {
              const status = grantStatus(grant.status);
              return (
                <li key={grant.id} className="flex flex-wrap items-center gap-3">
                  <span className="font-bold">
                    {grant.mine
                      ? t("connector.grants.whoMine", { name: grant.userName })
                      : grant.userName}
                  </span>
                  <Badge tone={status.tone}>{t(status.key)}</Badge>
                  <Muted>
                    {t("connector.grants.dates", {
                      client: grant.clientName,
                      granted: formatDateTime(new Date(grant.grantedAt)),
                      expires: formatDateTime(new Date(grant.expiresAt)),
                    })}
                  </Muted>
                  {grant.status === "active" && (
                    <Button
                      variant="danger"
                      disabled={busy}
                      aria-label={t("connector.grants.revokeOf", { name: grant.userName })}
                      onClick={() => onRevoke(grant.id)}
                    >
                      {t("connector.grants.revoke")}
                    </Button>
                  )}
                </li>
              );
            })}
          </ul>
        )}
      </Card>

      <Card role="group" aria-label={t("connector.help.title")} className="flex flex-col gap-3">
        <SubHeading>{t("connector.help.title")}</SubHeading>
        <ol className="flex list-decimal flex-col gap-2 pl-5">
          <li>{t("connector.help.step1")}</li>
          <li>{t("connector.help.step2")}</li>
          <li>
            {state.mcpUrl
              ? t("connector.help.url", { url: state.mcpUrl })
              : t("connector.help.notConfigured")}
          </li>
          <li>
            {state.clientId
              ? t("connector.help.clientId", { id: state.clientId })
              : t("connector.help.notConfigured")}
          </li>
          <li>{t("connector.help.step4")}</li>
          <li>{t("connector.help.step5")}</li>
          <li>{t("connector.help.step6")}</li>
        </ol>
        <p className="text-sm text-ink-muted">{t("connector.help.writes")}</p>
      </Card>
    </div>
  );
}
