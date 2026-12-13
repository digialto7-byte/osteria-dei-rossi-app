"use client";

import { useState } from "react";
import { InfoTip } from "@/components/info-tip";
import { Button, Card, ErrorAlert, Field, Muted, Select } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { mergeTargets, previewLines } from "@/lib/ingredients/merge-view";
import type { Ingredient } from "@/server/master/ingredients";
import type { MergePreview, MergeResult } from "@/server/master/merge-ingredients";

/**
 * «Unisci con…»: pick the ingredient that stays, read what would change (GET /api/ingredients/:id/merge?target=…), then
 * confirm (POST). The source is the ingredient of the row. Owner and admin only (the page shows it only to them; the API
 * and Postgres check again). Every sentence comes from merge-view: no data logic here.
 */
export function MergeForm({
  source,
  all,
  onDone,
  onCancel,
}: {
  source: Ingredient;
  all: readonly Ingredient[];
  onDone: (message: string) => void;
  onCancel: () => void;
}) {
  const targets = mergeTargets(all, source);
  const [targetId, setTargetId] = useState("");
  const [preview, setPreview] = useState<MergePreview | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function choose(id: string) {
    setTargetId(id);
    setPreview(null);
    setError(null);
    if (!id) return;
    setBusy(true);
    const result = await apiJson<{ preview: MergePreview }>(
      `/api/ingredients/${source.id}/merge?target=${encodeURIComponent(id)}`,
    );
    setBusy(false);
    if (!result.ok) return setError(result.error.message);
    setPreview(result.data.preview);
  }

  async function confirm() {
    setBusy(true);
    setError(null);
    const result = await apiJson<{ merge: MergeResult }>(`/api/ingredients/${source.id}/merge`, {
      method: "POST",
      body: { targetId },
    });
    setBusy(false);
    if (!result.ok) return setError(result.error.message);
    onDone(t("merge.done", { source: source.name, target: preview?.target.name ?? "" }));
  }

  const lines = preview ? previewLines(preview) : null;

  return (
    <Card className="flex flex-col gap-3" aria-label={t("merge.title", { name: source.name })}>
      <p className="font-bold">{t("merge.title", { name: source.name })}</p>
      <InfoTip>{t("merge.intro", { name: source.name })}</InfoTip>
      {targets.length === 0 ? (
        <Muted>{t("merge.noTargets")}</Muted>
      ) : (
        <Field label={t("merge.target")}>
          <Select value={targetId} onChange={(e) => void choose(e.target.value)} disabled={busy}>
            <option value="">{t("merge.chooseTarget")}</option>
            {targets.map((target) => (
              <option key={target.id} value={target.id}>
                {target.name}
              </option>
            ))}
          </Select>
        </Field>
      )}
      {lines && (
        <>
          <ul className="list-disc pl-5">
            {lines.changes.map((line) => (
              <li key={line}>{line}</li>
            ))}
          </ul>
          {lines.blockers.length > 0 && (
            <div role="alert" className="flex flex-col gap-1">
              <p className="font-bold">{t("merge.blockersTitle")}</p>
              <ul className="list-disc pl-5">
                {lines.blockers.map((line) => (
                  <li key={line}>{line}</li>
                ))}
                {lines.stock.map((line) => (
                  <li key={line}>{line}</li>
                ))}
              </ul>
            </div>
          )}
          {lines.warnings.length > 0 && (
            <div className="flex flex-col gap-1">
              <p className="font-bold">{t("merge.warningsTitle")}</p>
              <ul className="list-disc pl-5">
                {lines.warnings.map((line) => (
                  <li key={line}>{line}</li>
                ))}
              </ul>
            </div>
          )}
        </>
      )}
      <ErrorAlert message={error} />
      <div className="flex flex-wrap gap-2">
        <Button
          type="button"
          variant="danger"
          disabled={busy || !lines?.canConfirm}
          onClick={() => void confirm()}
        >
          {t("merge.confirm")}
        </Button>
        <Button type="button" variant="secondary" onClick={onCancel} disabled={busy}>
          {t("common.cancel")}
        </Button>
      </div>
    </Card>
  );
}
