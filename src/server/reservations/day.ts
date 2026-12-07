import type { SupabaseClient } from "@supabase/supabase-js";
import type { AppRole } from "@/lib/api/with-api";
import { mapReservationsDbError } from "./errors";
import {
  parseReply,
  pendingCountOutput,
  pendingRequestsOutput,
  reservationBoardOutput,
  reservationDetailOutput,
  reservationsDayOutput,
  waiterReservationDetailOutput,
  waiterReservationsDayOutput,
} from "./output";

// Owner and admin read the booking with `emailStatus` (and the suggestion on the detail); the waiter's reply has neither. The role is the session's, so the
// schema that checks the reply is the one of the role: a key the role must not see is a parse error, never a field on a screen.
const seesEmailStatus = (role: AppRole): boolean => role === "owner" || role === "admin";

/** GET /api/reservations?date=: one business day by service with its bookings. No date is today's business date (the database's rule). */
export async function getReservationsDay(supabase: SupabaseClient, role: AppRole, date?: string) {
  const { data, error } = await supabase.rpc("reservations_day", { p_date: date ?? null });
  if (error) throw mapReservationsDbError(error);
  return parseReply(
    seesEmailStatus(role) ? reservationsDayOutput : waiterReservationsDayOutput,
    data,
  );
}

/** GET /api/reservations/:id: one booking with its events and, for owner and admin on a pending or accepted one, the table suggestion. */
export async function getReservationDetail(supabase: SupabaseClient, role: AppRole, id: string) {
  const { data, error } = await supabase.rpc("reservation_detail", { p_id: id });
  if (error) throw mapReservationsDbError(error);
  return parseReply(
    seesEmailStatus(role) ? reservationDetailOutput : waiterReservationDetailOutput,
    data,
  );
}

/** GET /api/reservations/pending-count: the requests still to answer (the badge of Prenotazioni). */
export async function getPendingCount(supabase: SupabaseClient) {
  const { data, error } = await supabase.rpc("reservations_pending_count");
  if (error) throw mapReservationsDbError(error);
  return parseReply(pendingCountOutput, data);
}

/** GET /api/reservations/board: the room's active tables and groups (names, positions, membership) for the board view; owner, admin and waiter. */
export async function getReservationBoard(supabase: SupabaseClient) {
  const { data, error } = await supabase.rpc("reservation_board");
  if (error) throw mapReservationsDbError(error);
  return parseReply(reservationBoardOutput, data);
}

/**
 * GET /api/reservations/pending: the requests still to answer on every future date, soonest first (owner and admin). Which bookings and when they arrived is one RLS-protected
 * select of `reservation` (the tenant is the session's; no service role); each row is then the day's own row (`reservations_day`, the same serializer and the same `actions`), one read
 * per date that holds a request, so no field, status or button is decided here.
 */
export async function getPendingRequests(supabase: SupabaseClient, now: Date = new Date()) {
  const { data, error } = await supabase
    .from("reservation")
    .select("id, business_date, created_at")
    .eq("status", "pending")
    .gt("starts_at", now.toISOString());
  if (error) throw mapReservationsDbError(error);
  const asked = new Map<string, string>(
    (data ?? []).map((r: { id: string; created_at: string }) => [r.id, r.created_at]),
  );
  const dates = [...new Set((data ?? []).map((r: { business_date: string }) => r.business_date))];
  const days = await Promise.all(dates.map((date) => getReservationsDay(supabase, "owner", date)));
  const rows = days
    .flatMap((day) => day.services.flatMap((service) => service.reservations))
    .filter((row) => row.status === "pending" && asked.has(row.id))
    .map((row) => ({ ...row, createdAt: asked.get(row.id)! }))
    .sort((a, b) => a.startsAt.localeCompare(b.startsAt) || a.id.localeCompare(b.id));
  return parseReply(pendingRequestsOutput, { reservations: rows });
}
