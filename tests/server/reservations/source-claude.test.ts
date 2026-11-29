import { describe, expect, it } from "vitest";
import {
  reservationDetailOutput,
  reservationsDayOutput,
  waiterReservationsDayOutput,
} from "@/server/reservations/output";
import {
  RESERVATIONS_DAY,
  ROW_ACCEPTED,
  WAITER_RESERVATIONS_DAY,
} from "../../helpers/reservations-data";

// MCP connector PR 3b (plan §13.2, AT13): a booking made through Claude (source claude) must not break Prenotazioni. Review of PR 3b: the day view,
// the waiter's day view and the detail parse it; any other source is still refused.
const withSource = <T extends { services: { reservations: unknown[] }[] }>(
  day: T,
  source: string,
): T => ({
  ...day,
  services: day.services.map((s) => ({
    ...s,
    reservations: s.reservations.map((r) => ({ ...(r as object), source })),
  })),
});

describe("the reservation source claude", () => {
  it("parses in the owner's and the waiter's day view", () => {
    expect(reservationsDayOutput.safeParse(withSource(RESERVATIONS_DAY, "claude")).success).toBe(
      true,
    );
    expect(
      waiterReservationsDayOutput.safeParse(withSource(WAITER_RESERVATIONS_DAY, "claude")).success,
    ).toBe(true);
  });

  it("parses in the detail", () => {
    const detail = {
      ...ROW_ACCEPTED,
      source: "claude",
      events: [],
      suggestion: null,
      seatChoices: [],
    };
    const parsed = reservationDetailOutput.safeParse(detail);
    expect(parsed.error?.issues.filter((i) => i.path.includes("source")) ?? []).toEqual([]);
  });

  it("an unknown source is still refused", () => {
    expect(reservationsDayOutput.safeParse(withSource(RESERVATIONS_DAY, "phone")).success).toBe(
      false,
    );
  });
});
