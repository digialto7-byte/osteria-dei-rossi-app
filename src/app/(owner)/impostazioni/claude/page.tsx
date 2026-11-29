"use client";

import { useEffect, useState } from "react";
import { ConnectorSection } from "@/components/connector/connector-section";
import { ErrorAlert, Heading, Muted } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import type { ConnectorState } from "@/server/connector/output";

type Load =
  { kind: "loading" } | { kind: "ok"; state: ConnectorState } | { kind: "error"; message: string };

async function loadConnector(): Promise<Load> {
  const result = await apiJson<ConnectorState>("/api/connector");
  return result.ok
    ? { kind: "ok", state: result.data }
    : { kind: "error", message: result.error.message };
}

/** Impostazioni › «Collegamento a Claude» (MCP plan §6). Reads GET /api/connector; the switch and «Revoca» post, then read again. */
export default function ConnectorPage() {
  const [load, setLoad] = useState<Load>({ kind: "loading" });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    void loadConnector().then(setLoad);
  }, []);

  async function act(path: string, body: unknown, failure: string) {
    setBusy(true);
    setError(null);
    const result = await apiJson<unknown>(path, { method: "POST", body });
    if (!result.ok) setError(result.error.message || failure);
    setLoad(await loadConnector());
    setBusy(false);
  }

  return (
    <>
      <Heading>{t("connector.title")}</Heading>
      {load.kind === "loading" && <Muted>{t("common.loading")}</Muted>}
      {load.kind === "error" && <ErrorAlert message={load.message} />}
      {load.kind === "ok" && (
        <ConnectorSection
          state={load.state}
          busy={busy}
          error={error}
          onToggle={(enabled) =>
            void act("/api/connector/switch", { enabled }, t("connector.switch.error"))
          }
          onRevoke={(id) =>
            void act(`/api/connector/grants/${id}/revoke`, {}, t("connector.grants.revokeError"))
          }
        />
      )}
    </>
  );
}
