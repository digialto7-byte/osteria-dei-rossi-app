"use client";

import { useEffect, useState } from "react";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import { printSettingsSchema, type PrintSettings } from "@/lib/printing/settings";

/** The venue's print settings from GET /api/settings/print; an error message instead when the read fails (no silent default size). */
export function usePrintSettings(): {
  settings: PrintSettings | null;
  error: string | null;
  reload: () => void;
} {
  const [settings, setSettings] = useState<PrintSettings | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [tick, setTick] = useState(0);
  useEffect(() => {
    let live = true;
    void (async () => {
      const result = await apiJson<PrintSettings>("/api/settings/print");
      if (!live) return;
      if (!result.ok) return setError(result.error.message);
      const parsed = printSettingsSchema.safeParse(result.data);
      if (parsed.success) {
        setSettings(parsed.data);
        setError(null);
      } else setError(t("common.genericError"));
    })();
    return () => {
      live = false;
    };
  }, [tick]);
  return { settings, error, reload: () => setTick((n) => n + 1) };
}
