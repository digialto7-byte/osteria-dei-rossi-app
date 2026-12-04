import { redirect } from "next/navigation";

/** Founder 2026-12-03: «Centri di costo» moved inside the Costi fissi page; the old URL keeps working. */
export default function CostCentresRedirect() {
  redirect("/costi/impostazioni#centri-di-costo");
}
