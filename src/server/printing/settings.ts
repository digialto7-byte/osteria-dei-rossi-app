import type { SupabaseClient } from "@supabase/supabase-js";
import { printSettingsSchema } from "@/lib/printing/settings";

/** GET /api/settings/print: public.print_settings(), any role of a tenant (no cost: two sizes and a switch). */
export async function getPrintSettings(supabase: SupabaseClient) {
  const { data, error } = await supabase.rpc("print_settings");
  if (error) throw new Error(`print_settings failed: ${error.code ?? "no code"}`);
  return printSettingsSchema.parse(data);
}
