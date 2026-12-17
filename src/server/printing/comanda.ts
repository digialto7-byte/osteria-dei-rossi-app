import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { ApiError } from "@/lib/api/errors";
import { t } from "@/lib/i18n";
import { mapKitchenDbError } from "@/server/kitchen/errors";
import { kitchenTicket } from "@/server/kitchen/output";
import type { DbError } from "@/server/master/db-errors";

/** The most line ids one print read takes (the SQL refuses more, 22023). */
export const MAX_PRINT_LINES = 50;

/** Strict output of GET /api/kitchen/tickets/print: the kitchen's own ticket shape (no euro value anywhere; an undeclared key is a 500). */
export const comandaTicketsOutput = z.strictObject({ tickets: z.array(kitchenTicket) });
export type ComandaTickets = z.infer<typeof comandaTicketsOutput>;

const UUID = z.uuid();

/** `?lines=<uuid>,<uuid>`: 1 to 50 distinct ids and no other parameter, else 400. */
export function parseLinesQuery(url: URL): string[] {
  const keys = [...url.searchParams.keys()];
  const raw = url.searchParams.get("lines");
  if (keys.length !== 1 || keys[0] !== "lines" || !raw) throw invalid();
  const ids = [...new Set(raw.split(","))];
  if (
    ids.length < 1 ||
    ids.length > MAX_PRINT_LINES ||
    ids.some((id) => !UUID.safeParse(id).success)
  )
    throw invalid();
  return ids;
}

function invalid() {
  return new ApiError(400, "invalid_request", "Richiesta non valida.");
}

/** A waiter asking for another person's comanda gets its own words; the rest maps as the kitchen's reads do. */
function mapError(error: DbError): ApiError | Error {
  if (error.code === "42501") return new ApiError(403, "forbidden", t("print.comanda.forbidden"));
  return mapKitchenDbError(error);
}

/** GET /api/kitchen/tickets/print: public.comanda_tickets, the kitchen tickets holding these lines (waiter: own or called only). */
export async function getComandaTickets(
  supabase: SupabaseClient,
  lineIds: string[],
): Promise<ComandaTickets> {
  const { data, error } = await supabase.rpc("comanda_tickets", { p_line_ids: lineIds });
  if (error) throw mapError(error);
  return comandaTicketsOutput.parse(data);
}
