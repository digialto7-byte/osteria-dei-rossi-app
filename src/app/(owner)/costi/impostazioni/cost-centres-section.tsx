"use client";

import { useState, type FormEvent } from "react";
import {
  Button,
  Card,
  Checkbox,
  ErrorAlert,
  Field,
  LedgerList,
  LedgerRow,
  Muted,
  TextInput,
  SubHeading,
  SuccessNote,
} from "@/components/ui";
import { CollapsibleAdd, useCollapsibleAdd } from "@/components/collapsible-add";
import { DeactivateButton } from "@/components/deactivate-button";
import { useApiList } from "@/components/use-api-list";
import { useMe } from "@/components/use-me";
import { useSuccessNote } from "@/components/use-success-note";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { canEditMasterData } from "@/lib/master/master-access";
import { InfoTip } from "@/components/info-tip";

interface CostCentre {
  id: string;
  name: string;
  isActive: boolean;
  countsAsFixed: boolean;
}

/** Same limit as cost_centre's check and the API's Zod schema. */
const NAME_MAX = 60;

/**
 * «Centri di costo», a section of the Costi fissi page (founder 2026-12-03: fixed costs = cost centres): where non-stock invoice
 * lines are booked. Owner and admin only (the API and RLS refuse the others). Add, rename, deactivate and reactivate, and switch
 * «Conta nei costi fissi»; nothing is deleted. Duplicate names (ignoring case) come back from the API with their Italian message.
 */
export function CostCentresSection() {
  const list = useApiList<CostCentre>("/api/cost-centres", "costCentres");
  const [name, setName] = useState("");
  const [renaming, setRenaming] = useState<string | null>(null);
  const [newName, setNewName] = useState("");
  const feedback = useSuccessNote();
  const add = useCollapsibleAdd(list.items?.length ?? null);
  const role = useMe().me?.user.role ?? null;
  const canEdit = role !== null && canEditMasterData(role);

  async function create(event: FormEvent) {
    event.preventDefault();
    const result = await apiJson("/api/cost-centres", { method: "POST", body: { name } });
    if (!result.ok) return list.setError(result.error.message);
    list.setError(null);
    setName("");
    feedback.show(t("costCentres.added"));
    add.hide();
    await list.reload();
  }

  async function patch(
    centre: CostCentre,
    body: { name?: string; isActive?: boolean; countsAsFixed?: boolean },
  ) {
    const result = await apiJson(`/api/cost-centres/${centre.id}`, { method: "PATCH", body });
    if (!result.ok) {
      list.setError(result.error.message);
      return false;
    }
    list.setError(null);
    await list.reload();
    return true;
  }

  async function rename(event: FormEvent, centre: CostCentre) {
    event.preventDefault();
    if (await patch(centre, { name: newName })) {
      setRenaming(null);
      feedback.show(t("costCentres.renamed"));
    }
  }

  return (
    <section
      id="centri-di-costo"
      aria-labelledby="centri-di-costo-title"
      className="flex scroll-mt-4 flex-col gap-3"
    >
      <SubHeading id="centri-di-costo-title">{t("costCentres.title")}</SubHeading>
      <InfoTip>{t("costCentres.intro")}</InfoTip>
      <InfoTip>{t("costCentres.countsAsFixedHint")}</InfoTip>
      {canEdit && (
        <CollapsibleAdd label={t("costCentres.addButton")} open={add.open} onShow={add.show}>
          <Card>
            <form
              method="post"
              onSubmit={create}
              className="flex flex-col gap-4"
              aria-label={t("costCentres.new")}
            >
              <Field label={t("common.name")}>
                <TextInput
                  value={name}
                  onChange={(e) => {
                    feedback.clear();
                    setName(e.target.value);
                  }}
                  required
                  maxLength={NAME_MAX}
                />
              </Field>
              <Button type="submit">{t("common.add")}</Button>
            </form>
          </Card>
        </CollapsibleAdd>
      )}
      {feedback.note && <SuccessNote role="status">{feedback.note}</SuccessNote>}
      <ErrorAlert message={list.error} />
      <Checkbox
        label={t("common.showInactive")}
        checked={list.showInactive}
        onChange={(e) => list.setShowInactive(e.target.checked)}
      />
      {list.items === null ? (
        !list.error && <Muted>{t("common.loading")}</Muted>
      ) : list.items.length === 0 ? (
        <Muted>{t("common.empty")}</Muted>
      ) : (
        <LedgerList>
          {list.items.map((centre) => (
            <LedgerRow
              key={centre.id}
              className="flex flex-wrap items-center justify-between gap-3 py-2.5"
            >
              {renaming === centre.id ? (
                <form
                  method="post"
                  onSubmit={(event) => void rename(event, centre)}
                  className="flex w-full flex-wrap items-center gap-2"
                >
                  <TextInput
                    aria-label={t("costCentres.renameLabel", { name: centre.name })}
                    value={newName}
                    onChange={(e) => setNewName(e.target.value)}
                    required
                    maxLength={NAME_MAX}
                    className="min-w-0 flex-1"
                  />
                  <Button type="submit">{t("common.save")}</Button>
                  <Button variant="quiet" onClick={() => setRenaming(null)}>
                    {t("common.cancel")}
                  </Button>
                </form>
              ) : (
                <>
                  <span className="min-w-0 [overflow-wrap:anywhere]">
                    <span className="font-bold">{centre.name}</span>
                    {!centre.isActive && (
                      <span className="text-ink-muted"> ({t("common.inactive")})</span>
                    )}
                  </span>
                  {canEdit && (
                    <span className="flex flex-wrap items-center gap-2">
                      <Checkbox
                        label={t("costCentres.countsAsFixed")}
                        aria-label={t("costCentres.countsAsFixedLabel", { name: centre.name })}
                        checked={centre.countsAsFixed}
                        onChange={() =>
                          void patch(centre, { countsAsFixed: !centre.countsAsFixed })
                        }
                      />
                      <Button
                        variant="secondary"
                        aria-label={t("costCentres.renameButtonLabel", { name: centre.name })}
                        onClick={() => {
                          feedback.clear();
                          setNewName(centre.name);
                          setRenaming(centre.id);
                        }}
                      >
                        {t("costCentres.rename")}
                      </Button>
                      <DeactivateButton
                        name={centre.name}
                        isActive={centre.isActive}
                        onToggle={() => void patch(centre, { isActive: !centre.isActive })}
                      />
                    </span>
                  )}
                </>
              )}
            </LedgerRow>
          ))}
        </LedgerList>
      )}
    </section>
  );
}
