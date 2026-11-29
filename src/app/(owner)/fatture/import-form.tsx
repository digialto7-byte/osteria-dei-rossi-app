import Link from "next/link";
import { Badge, LedgerList, LedgerRow, linkClass } from "@/components/ui";
import { t } from "@/lib/i18n";

interface ImportFile {
  name: string;
  entry: string | null;
  status: "imported" | "duplicate" | "refused" | "ignored";
  invoices: { id: string }[];
  duplicateOf: string | null;
  error: { code: string; message: string } | null;
}

export interface ImportReply {
  files: ImportFile[];
  totals: { imported: number; duplicate: number; refused: number };
}

const TONE = {
  imported: "success",
  duplicate: "info",
  refused: "danger",
  ignored: "neutral",
} as const;

/**
 * What happened to each file of an import through POST /api/invoices/import (the upload form sends them; the server reads and
 * decides, nothing here parses): the totals, then a row per file.
 */
export function ImportResultView({ reply }: { reply: ImportReply }) {
  return (
    <>
      <p role="status">{t("invoices.import.summary", reply.totals)}</p>
      <LedgerList>
        {reply.files.map((file, index) => {
          const id = file.invoices[0]?.id ?? file.duplicateOf;
          return (
            <LedgerRow key={index}>
              <span className="min-w-0 [overflow-wrap:anywhere]">
                {file.entry ? `${file.name} › ${file.entry}` : file.name}
              </span>
              <Badge tone={TONE[file.status]}>{t(`invoices.import.${file.status}`)}</Badge>
              {file.error && file.status === "refused" && (
                <span className="text-ink-muted">{file.error.message}</span>
              )}
              {id && (
                <Link href={`/fatture/${id}`} className={linkClass}>
                  {t("invoices.import.open")}
                </Link>
              )}
            </LedgerRow>
          );
        })}
      </LedgerList>
    </>
  );
}
