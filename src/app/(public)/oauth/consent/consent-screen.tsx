"use client";

import { useEffect, useState } from "react";
import { Button, ErrorAlert, Muted, Select } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { CONSENT_VERSION } from "@/server/connector/consent-version";
import type { ConsentView } from "@/server/connector/consent";

type Loaded = Exclude<ConsentView, { redirectUrl: string }>;

const REASON_KEY = {
  pin: "connector.consent.reason.pin",
  role: "connector.consent.reason.role",
  disabled: "connector.consent.reason.disabled",
} as const;

/** Follows a redirect the server checked (an absolute URL of the OAuth client). */
function follow(url: string) {
  window.location.assign(url);
}

/**
 * The consent screen (MCP plan §2.2): who asks, what Claude may read and what it never sees, the venue chooser (only eligible venues can be picked),
 * «Consenti» and «Rifiuta». With no eligible venue, or a client that is not the configured «Claude», only «Rifiuta» is shown. The browser makes no
 * Supabase call: it reads GET /api/connector/consent and posts to /api/connector/grants or /api/connector/consent/deny (rule 6).
 */
export function ConsentScreen({ authorizationId }: { authorizationId: string }) {
  const [view, setView] = useState<Loaded | null>(null);
  const [tenantId, setTenantId] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [leaving, setLeaving] = useState(false);

  useEffect(() => {
    let live = true;
    void apiJson<ConsentView>(
      `/api/connector/consent?authorization_id=${encodeURIComponent(authorizationId)}`,
    ).then((result) => {
      if (!live) return;
      if (!result.ok) {
        setError(result.error.message || t("connector.consent.error.generic"));
        return;
      }
      if ("redirectUrl" in result.data) {
        setLeaving(true);
        follow(result.data.redirectUrl);
        return;
      }
      setView(result.data);
      const first = result.data.venues.find((v) => v.eligible);
      setTenantId(first?.tenantId ?? "");
    });
    return () => {
      live = false;
    };
  }, [authorizationId]);

  async function decide(path: string, body: Record<string, string | number>) {
    setBusy(true);
    setError(null);
    const result = await apiJson<{ redirectUrl: string }>(path, { method: "POST", body });
    if (result.ok) {
      setLeaving(true);
      follow(result.data.redirectUrl);
      return;
    }
    setBusy(false);
    setError(result.error.message || t("connector.consent.error.generic"));
  }

  if (leaving) return <Muted>{t("connector.consent.redirecting")}</Muted>;
  if (view === null) {
    return error === null ? (
      <Muted>{t("connector.consent.loading")}</Muted>
    ) : (
      <ErrorAlert message={error} />
    );
  }
  const eligible = view.venues.filter((v) => v.eligible);
  const canAllow = view.clientKnown && eligible.length > 0;
  return (
    <div className="flex flex-col gap-4">
      <p>{t("connector.consent.intro", { client: view.clientName })}</p>
      <p>{t("connector.consent.reads")}</p>
      <p>{t("connector.consent.never")}</p>
      {!view.clientKnown && <Muted>{t("connector.consent.unknownClient")}</Muted>}
      {view.clientKnown && eligible.length === 0 && <Muted>{t("connector.consent.none")}</Muted>}
      {canAllow && (
        <label className="flex flex-col gap-1">
          <span className="font-bold">{t("connector.consent.venue")}</span>
          <Select
            name="tenant"
            value={tenantId}
            disabled={busy}
            onChange={(e) => setTenantId(e.target.value)}
          >
            {view.venues.map((v) => (
              <option key={v.tenantId} value={v.tenantId} disabled={!v.eligible}>
                {v.reason === null ? v.name : `${v.name} (${t(REASON_KEY[v.reason])})`}
              </option>
            ))}
          </Select>
        </label>
      )}
      <ErrorAlert message={error} />
      <div className="flex flex-wrap gap-3">
        {canAllow && (
          <Button
            disabled={busy || tenantId === ""}
            onClick={() =>
              void decide("/api/connector/grants", {
                authorization_id: view.authorizationId,
                tenant_id: tenantId,
                consent_version: CONSENT_VERSION,
              })
            }
          >
            {t("connector.consent.allow")}
          </Button>
        )}
        <Button
          variant="secondary"
          disabled={busy}
          onClick={() =>
            void decide("/api/connector/consent/deny", { authorization_id: view.authorizationId })
          }
        >
          {t("connector.consent.deny")}
        </Button>
      </div>
    </div>
  );
}
