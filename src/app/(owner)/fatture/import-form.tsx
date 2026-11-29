"use client";

import Link from "next/link";
import { useRef, useState, type FormEvent } from "react";
import {
  Badge,
  Button,
  Card,
  Field,
  FilePicker,
  LedgerList,
  LedgerRow,
  linkClass,
  SubHeading,
} from "@/components/ui";
import { apiUpload } from "@/lib/api/client";
import { t } from "@/lib/i18n";

interface ImportFile {
  name: string;
  entry: string | null;
  status: "imported" | "duplicate" | "refused" | "ignored";
  invoices: { id: string }[];
  duplicateOf: string | null;
  error: { code: string; message: string } | null;
}

interface ImportReply {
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
 * Imports the e-invoice files downloaded from the tax portal (several .xml or .p7m, or a .zip of them) through
 * POST /api/invoices/import, and lists what happened to each file. The server reads and decides; nothing here parses.
 */
export function ImportForm({ onImported }: { onImported: () => void | Promise<void> }) {
  const [files, setFiles] = useState<File[]>([]);
  const [key, setKey] = useState(0);
  const [busy, setBusy] = useState(false);
  const [reply, setReply] = useState<ImportReply | null>(null);
  const [error, setError] = useState<string | null>(null);
  const resultRef = useRef<HTMLDivElement>(null);

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (files.length === 0) return;
    setBusy(true);
    setReply(null);
    setError(null);
    const body = new FormData();
    for (const file of files) body.append("file", file);
    const result = await apiUpload<ImportReply>("/api/invoices/import", body);
    setBusy(false);
    if (!result.ok) {
      setError(result.error.message);
    } else {
      setReply(result.data);
      setFiles([]);
      setKey((k) => k + 1);
      await onImported();
    }
    resultRef.current?.focus();
  }

  return (
    <Card>
      <form
        method="post"
        onSubmit={submit}
        className="flex flex-col gap-4"
        aria-label={t("invoices.import.title")}
      >
        <SubHeading>{t("invoices.import.title")}</SubHeading>
        <Field label={t("invoices.import.choose")} hint={t("invoices.import.hint")}>
          <FilePicker
            key={key}
            multiple
            accept=".xml,.p7m,.zip,application/xml,text/xml,application/pkcs7-mime,application/zip"
            fileName={
              files.length === 0
                ? null
                : files.length === 1
                  ? files[0]!.name
                  : t("invoices.import.picked", { count: files.length })
            }
            onChange={(e) => {
              setReply(null);
              setError(null);
              setFiles(Array.from(e.target.files ?? []));
            }}
          />
        </Field>
        {busy && (
          <p role="status" className="text-ink-muted">
            {t("invoices.import.working")}
          </p>
        )}
        <Button type="submit" disabled={busy || files.length === 0} aria-busy={busy}>
          {t("invoices.import.submit")}
        </Button>
        <div
          ref={resultRef}
          tabIndex={-1}
          data-testid="import-result"
          className="flex flex-col gap-3 outline-none"
        >
          {error && <p role="alert">{error}</p>}
          {reply && (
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
          )}
        </div>
      </form>
    </Card>
  );
}
