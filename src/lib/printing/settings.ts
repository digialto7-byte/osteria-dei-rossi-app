import { z } from "zod";

// The venue's print settings (public.print_settings(), plan 2026-12-13-label-and-comanda-printing §5). The ranges mirror the CHECKs on
// public.tenant and the P0001 print_setting_invalid of public.set_tenant_settings; the database stays the authority
// (tests/parity/print-settings-parity.test.ts keeps the numbers equal).

/** The roll: Brother DK 62 mm continuous. The width never changes; only the length of a label is a setting. */
export const LABEL_WIDTH_MM = 62;
export const LABEL_LENGTH_MIN_MM = 25;
export const LABEL_LENGTH_MAX_MM = 120;
export const LABEL_LENGTH_DEFAULT_MM = 40;
export const PRINT_SCALE_MIN_PCT = 50;
export const PRINT_SCALE_MAX_PCT = 200;
export const PRINT_SCALE_DEFAULT_PCT = 100;

export const printSettingsSchema = z.strictObject({
  labelLengthMm: z.number().int().min(LABEL_LENGTH_MIN_MM).max(LABEL_LENGTH_MAX_MM),
  printScalePct: z.number().int().min(PRINT_SCALE_MIN_PCT).max(PRINT_SCALE_MAX_PCT),
  comandaPrint: z.boolean(),
});

export type PrintSettings = z.infer<typeof printSettingsSchema>;

/** Who changes the print settings and sees the test print page: owner and admin (set_tenant_settings repeats the check in Postgres). */
export function canManagePrinting(role: string | null | undefined): boolean {
  return role === "owner" || role === "admin";
}

/** The test page is at least this long, so the ruler, the box and the QR fit whatever the label length. */
export const TEST_PAGE_MIN_MM = 42;
