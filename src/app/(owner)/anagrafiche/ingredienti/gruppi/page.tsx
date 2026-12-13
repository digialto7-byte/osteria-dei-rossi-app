"use client";

import { useState } from "react";
import {
  Badge,
  Button,
  Checkbox,
  ErrorAlert,
  Field,
  Heading,
  LedgerList,
  LedgerRow,
  Muted,
  Select,
  SubHeading,
  SuccessNote,
} from "@/components/ui";
import { BackLink } from "@/components/back-link";
import { InfoTip } from "@/components/info-tip";
import { useApiList } from "@/components/use-api-list";
import { useMe } from "@/components/use-me";
import { useSuccessNote } from "@/components/use-success-note";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { INGREDIENT_GROUPS, type IngredientGroup } from "@/lib/ingredients/groups";
import { byGroup, chunkIds, groupLabel, suggestionBatches } from "@/lib/ingredients/group-view";
import { canEditMasterData } from "@/lib/master/master-access";
import type { Ingredient } from "@/server/master/ingredients";
import type { GroupSuggestion } from "@/server/master/ingredient-groups";

type BulkBody = { ids: string[]; group?: IngredientGroup | null; isDrink?: boolean };

/**
 * «Gruppi» (owner and admin): every active stock item by group, «Da assegnare» first. Select items, then «Sposta in
 * gruppo» or the drink toggle. «Suggerisci gruppi» asks the server for keyword suggestions and shows them ticked next to
 * each item; nothing is saved until the person confirms (Rule B).
 */
export default function IngredientGroupsPage() {
  const list = useApiList<Ingredient>("/api/ingredients", "ingredients");
  const role = useMe().me?.user.role ?? null;
  const canEdit = role !== null && canEditMasterData(role);
  const feedback = useSuccessNote();
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [target, setTarget] = useState<IngredientGroup | "">("");
  const [busy, setBusy] = useState(false);
  const [suggestions, setSuggestions] = useState<GroupSuggestion[] | null>(null);
  const [accepted, setAccepted] = useState<Set<string>>(new Set());
  // The «Bevanda» tick of each suggestion, confirmed apart from its group (cooking wine stays an ingredient).
  const [acceptedDrinks, setAcceptedDrinks] = useState<Set<string>>(new Set());
  const [noSuggestions, setNoSuggestions] = useState(false);

  const flip = (set: Set<string>, ids: string[], on: boolean) => {
    const next = new Set(set);
    for (const id of ids) {
      if (on) next.add(id);
      else next.delete(id);
    }
    return next;
  };

  async function send(bodies: BulkBody[]) {
    setBusy(true);
    feedback.clear();
    let updated = 0;
    for (const body of bodies) {
      const result = await apiJson<{ updated: number }>("/api/ingredients/groups", {
        method: "PATCH",
        body,
      });
      if (!result.ok) {
        setBusy(false);
        list.setError(result.error.message);
        await list.reload();
        return false;
      }
      updated += result.data.updated;
    }
    setBusy(false);
    feedback.show(t("groups.moved", { n: updated }));
    await list.reload();
    return true;
  }

  async function move() {
    if (selected.size === 0) return;
    const bodies = chunkIds([...selected]).map((ids) => ({ ids, group: target || null }));
    if (await send(bodies)) setSelected(new Set());
  }

  async function setDrink(isDrink: boolean) {
    if (selected.size === 0) return;
    if (await send(chunkIds([...selected]).map((ids) => ({ ids, isDrink }))))
      setSelected(new Set());
  }

  async function suggest() {
    feedback.clear();
    setNoSuggestions(false);
    const result = await apiJson<{ suggestions: GroupSuggestion[] }>(
      "/api/ingredients/group-suggestions",
    );
    if (!result.ok) return list.setError(result.error.message);
    const found = result.data.suggestions;
    setNoSuggestions(found.length === 0);
    setSuggestions(found.length > 0 ? found : null);
    setAccepted(new Set(found.map((suggestion) => suggestion.id)));
    setAcceptedDrinks(new Set(found.filter((s) => s.isDrink).map((s) => s.id)));
  }

  async function confirmSuggestions() {
    if (!suggestions) return;
    const batches = suggestionBatches(suggestions, accepted, acceptedDrinks);
    if (batches.length === 0) return setSuggestions(null);
    if (await send(batches)) setSuggestions(null);
  }

  const suggestionFor = new Map((suggestions ?? []).map((s) => [s.id, s]));
  const items = list.items ?? [];

  return (
    <>
      <BackLink href="/anagrafiche/ingredienti">{t("ingredients.title")}</BackLink>
      <Heading>{t("groups.title")}</Heading>
      <InfoTip>
        <span className="text-sm leading-snug">{t("groups.intro")}</span>
      </InfoTip>
      {feedback.note && <SuccessNote role="status">{feedback.note}</SuccessNote>}
      <ErrorAlert message={list.error} />
      {role !== null && !canEdit ? (
        <Muted>{t("connector.error.forbidden")}</Muted>
      ) : list.items === null ? (
        !list.error && <Muted>{t("common.loading")}</Muted>
      ) : (
        <>
          <div className="flex flex-col gap-3">
            {suggestions ? (
              <div className="flex flex-col gap-2" role="group" aria-label={t("groups.suggest")}>
                <p className="text-sm">{t("groups.suggestionsReady", { n: suggestions.length })}</p>
                <div className="flex flex-wrap gap-2">
                  <Button disabled={busy} onClick={() => void confirmSuggestions()}>
                    {t("groups.confirmSuggestions")}
                  </Button>
                  <Button variant="quiet" disabled={busy} onClick={() => setSuggestions(null)}>
                    {t("groups.discardSuggestions")}
                  </Button>
                </div>
              </div>
            ) : (
              <Button
                variant="secondary"
                className="self-start"
                disabled={busy}
                onClick={() => void suggest()}
              >
                {t("groups.suggest")}
              </Button>
            )}
            {noSuggestions && <Muted>{t("groups.noSuggestions")}</Muted>}
            {!suggestions && (
              <div className="flex flex-col gap-2" role="group" aria-label={t("groups.moveTo")}>
                <p className="text-sm text-ink-muted" aria-live="polite">
                  {t("groups.selected", { n: selected.size })}
                </p>
                <Field label={t("groups.moveTo")}>
                  <Select
                    value={target}
                    onChange={(event) => setTarget(event.target.value as IngredientGroup | "")}
                  >
                    <option value="">{groupLabel(null)}</option>
                    {INGREDIENT_GROUPS.map((group) => (
                      <option key={group} value={group}>
                        {groupLabel(group)}
                      </option>
                    ))}
                  </Select>
                </Field>
                <div className="flex flex-wrap gap-2">
                  <Button disabled={busy || selected.size === 0} onClick={() => void move()}>
                    {t("groups.move")}
                  </Button>
                  <Button
                    variant="secondary"
                    disabled={busy || selected.size === 0}
                    onClick={() => void setDrink(true)}
                  >
                    {t("groups.drinkOn")}
                  </Button>
                  <Button
                    variant="secondary"
                    disabled={busy || selected.size === 0}
                    onClick={() => void setDrink(false)}
                  >
                    {t("groups.drinkOff")}
                  </Button>
                </div>
              </div>
            )}
          </div>
          {byGroup(items).map((section) => {
            const ids = section.items.map((item) => item.id);
            const label = groupLabel(section.group);
            return (
              <section key={section.group ?? "none"} className="flex flex-col gap-2">
                <SubHeading>{`${label} (${section.items.length})`}</SubHeading>
                {!suggestions && (
                  <Checkbox
                    label={t("groups.selectGroup", { group: label })}
                    checked={ids.every((id) => selected.has(id))}
                    onChange={(event) => setSelected(flip(selected, ids, event.target.checked))}
                  />
                )}
                <LedgerList>
                  {section.items.map((item) => {
                    const suggestion = suggestionFor.get(item.id);
                    return (
                      <LedgerRow key={item.id} data-ingredient-id={item.id} className="py-1">
                        <div className="flex flex-wrap items-center gap-2">
                          {suggestions ? (
                            suggestion ? (
                              <Checkbox
                                label={`${item.name} · ${t("groups.suggested", { group: groupLabel(suggestion.group) })}`}
                                checked={accepted.has(item.id)}
                                onChange={(event) =>
                                  setAccepted(flip(accepted, [item.id], event.target.checked))
                                }
                              />
                            ) : (
                              <span className="min-h-tap py-2.5">{item.name}</span>
                            )
                          ) : (
                            <Checkbox
                              label={item.name}
                              aria-label={t("groups.select", { name: item.name })}
                              checked={selected.has(item.id)}
                              onChange={(event) =>
                                setSelected(flip(selected, [item.id], event.target.checked))
                              }
                            />
                          )}
                          {suggestion?.isDrink && !item.isDrink && (
                            <Checkbox
                              label={t("ingredients.isDrink")}
                              aria-label={t("groups.suggestedDrink", { name: item.name })}
                              disabled={!accepted.has(item.id)}
                              checked={accepted.has(item.id) && acceptedDrinks.has(item.id)}
                              onChange={(event) =>
                                setAcceptedDrinks(
                                  flip(acceptedDrinks, [item.id], event.target.checked),
                                )
                              }
                            />
                          )}
                          {item.isDrink && <Badge tone="info">{t("ingredients.drinkBadge")}</Badge>}
                        </div>
                      </LedgerRow>
                    );
                  })}
                </LedgerList>
              </section>
            );
          })}
        </>
      )}
    </>
  );
}
