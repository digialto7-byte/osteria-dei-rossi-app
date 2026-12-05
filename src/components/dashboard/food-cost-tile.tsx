import { Meter } from "@/components/charts/meter";
import { Tile } from "@/components/dashboard/tile";
import { Muted } from "@/components/ui";
import { formatPct, tileEmpty, tileHeadline } from "@/lib/dashboard/dashboard-view";
import { t, tn } from "@/lib/i18n";
import type { OwnerDashboard } from "@/server/dashboard/output";
import { InfoTip } from "@/components/info-tip";

type FoodCost = OwnerDashboard["tiles"]["foodCost"];

/** The menu's food cost %: a figure and a bar, with the honest hint that it is not weighted by sales. */
export function FoodCostTile({ tile }: { tile: FoodCost }) {
  const empty = tileEmpty("foodCost", { foodCost: tile });
  const title = t("dashboard.tile.foodCost");
  return (
    <Tile
      tileKey="foodCost"
      icon="percent"
      empty={empty !== null || tile.overallPct === null}
      title={title}
      href={tile.href}
      linkLabel={t("dashboard.link.foodCost")}
      headline={tileHeadline("foodCost", { foodCost: tile })}
    >
      {empty || tile.overallPct === null ? (
        <Muted>{t(empty ?? "dashboard.empty.foodCost")}</Muted>
      ) : (
        <>
          <Meter value={tile.overallPct} valueText={formatPct(tile.overallPct)} label={title} />
          <InfoTip>{t("dashboard.foodCost.hint")}</InfoTip>
          <p className="text-ink-muted">
            {tn("dashboard.foodCost.basis", tile.platesCounted)}
            {tile.platesIncomplete > 0
              ? ` · ${t("dashboard.foodCost.incomplete", { count: tile.platesIncomplete })}`
              : ""}
          </p>
        </>
      )}
    </Tile>
  );
}
