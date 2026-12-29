import { describe, expect, it } from "vitest";
import {
  reservationSettingsOutput,
  reservationsDayOutput,
  waiterReservationsDayOutput,
} from "@/server/reservations/output";
import { slotsReply } from "@/server/reservations/public/output";
import { mapReservationsDbError } from "@/server/reservations/errors";
import { ApiError } from "@/lib/api/errors";
import {
  RESERVATION_SETTINGS,
  RESERVATIONS_DAY,
  WAITER_RESERVATIONS_DAY,
} from "../../helpers/reservations-data";
import { SLOTS_REPLY } from "../../helpers/reservations-public-data";

// Service closures (20261229100000): the app is live before the database, so the replies of the old database, which have none of the new keys, must still parse.
const without = (reply: object) => {
  const old: Record<string, unknown> = { ...reply };
  delete old.closedServices;
  return old;
};
const CLOSED = [{ date: "2026-12-31", serviceKey: "cena" }];

describe("the replies of a database without the migration", () => {
  it.each([
    ["the settings", reservationSettingsOutput, RESERVATION_SETTINGS],
    ["the owner's day", reservationsDayOutput, RESERVATIONS_DAY],
    ["the waiter's day", waiterReservationsDayOutput, WAITER_RESERVATIONS_DAY],
  ])("%s without closedServices reads as none", (_name, schema, reply) => {
    expect(schema.parse(without(reply)).closedServices).toEqual([]);
  });

  it("the public slots without `closed` on a service parse, and nothing reads as closed", () => {
    const parsed = slotsReply.parse(SLOTS_REPLY);
    expect(parsed.services.some((service) => service.closed)).toBe(false);
  });

  it("saving a closure there (an unknown key, 22023) is a 400 with a message, not a crash", () => {
    const error = mapReservationsDbError({ code: "22023", message: "invalid_request" });
    expect(error).toBeInstanceOf(ApiError);
    expect(error).toMatchObject({ status: 400, message: "Richiesta non valida." });
  });
});

describe("the replies of the new database", () => {
  it("carry the closures; an unknown key inside one is still refused", () => {
    const day = { ...RESERVATIONS_DAY, closedServices: CLOSED };
    expect(reservationsDayOutput.parse(day).closedServices).toEqual(CLOSED);
    const extra = { ...day, closedServices: [{ ...CLOSED[0], note: "x" }] };
    expect(reservationsDayOutput.safeParse(extra).success).toBe(false);
  });

  it("a closed service on the public page is {key, name, slots: [], closed: true}", () => {
    const closed = { key: "cena", name: "Cena", slots: [], closed: true };
    expect(slotsReply.parse({ ...SLOTS_REPLY, services: [closed] }).services).toEqual([closed]);
  });
});
