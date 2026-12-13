import { describe, expect, it } from "vitest";
import { looksLikeCharge } from "@/lib/invoices/charge-lines";

describe("looksLikeCharge", () => {
  it.each([
    "Spese Trasporto (AC)",
    "Cauzioni addebito",
    "LAVORAZIONE (AC)",
    "Spese fisse",
    "Trasporto",
    "Contributo CONAI",
    "Imballo",
    "Imballaggio a perdere",
    "Spese di spedizione",
    "Cauzione vuoti",
  ])("%s is a charge", (description) => {
    expect(looksLikeCharge(description)).toBe(true);
  });

  it.each([
    "COCA COLA 33 CL",
    "Manzo muscolo",
    "Trasportatore frigo",
    "Pasta fresca",
    "Speck Alto Adige",
    "",
  ])("%s is not a charge", (description) => {
    expect(looksLikeCharge(description)).toBe(false);
  });
});
