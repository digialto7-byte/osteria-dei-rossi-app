import { beforeEach, describe, expect, it, vi } from "vitest";
import { ApiError } from "@/lib/api/errors";
import { buildZip } from "../../fixtures/fatturapa/build-zip";
import { fakePdf } from "../../helpers/fake-files";

const store = vi.fn();
const reportError = vi.fn();
vi.mock("@/server/invoices/xml-upload", () => ({
  storeXmlUpload: (...a: unknown[]) => store(...a),
}));
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const { importEInvoiceBatch, BATCH_MAX_INVOICES } = await import("@/server/invoices/xml-batch");

const XML = '<?xml version="1.0"?><p:FatturaElettronica versione="FPR12"/>';
const file = (filename: string, data: Uint8Array | string = XML) => ({
  bytes: typeof data === "string" ? new TextEncoder().encode(data) : data,
  declaredMime: "",
  filename,
});
const run = (files: ReturnType<typeof file>[]) =>
  importEInvoiceBatch(
    {} as never,
    { tenantId: "t" },
    files,
    new Date("2020-06-01T10:00:00Z"),
    "Europe/Rome",
  );

const imported = (id: string, duplicateOf: string | null = null) => ({
  invoice: { id },
  invoices: [
    {
      id,
      status: duplicateOf ? "duplicate" : "review",
      bodyIndex: 1,
      bodyCount: 1,
      number: "1",
      invoiceDate: "2020-05-01",
      supplierName: "F",
      grossTotal: 10,
      duplicateOf,
    },
  ],
});

beforeEach(() => {
  store.mockReset();
  reportError.mockReset();
  let n = 0;
  store.mockImplementation(async () => imported(`inv-${++n}`));
});

describe("importEInvoiceBatch", () => {
  it("imports each xml file and reports it by name", async () => {
    const out = await run([file("a.xml"), file("b.xml")]);
    expect(out.files.map((f) => [f.name, f.status])).toEqual([
      ["a.xml", "imported"],
      ["b.xml", "imported"],
    ]);
    expect(out.totals).toEqual({ imported: 2, duplicate: 0, refused: 0, ignored: 0 });
  });

  it("a refused file does not stop the others", async () => {
    store.mockReset();
    store
      .mockRejectedValueOnce(
        new ApiError(422, "xml_not_fatturapa", "Non è una fattura elettronica."),
      )
      .mockResolvedValueOnce(imported("inv-2"));
    const out = await run([file("a.xml"), file("b.xml")]);
    expect(out.files[0]).toMatchObject({ status: "refused", error: { code: "xml_not_fatturapa" } });
    expect(out.files[1]).toMatchObject({ status: "imported" });
    expect(out.totals).toEqual({ imported: 1, duplicate: 0, refused: 1, ignored: 0 });
  });

  it("reports a file already uploaded as a duplicate with the first invoice id", async () => {
    store.mockReset();
    store.mockRejectedValueOnce(
      new ApiError(409, "already_uploaded", "Questo file è già stato caricato.", {
        invoiceId: "first",
      }),
    );
    const out = await run([file("a.xml")]);
    expect(out.files[0]).toMatchObject({ status: "duplicate", duplicateOf: "first" });
    expect(out.totals.duplicate).toBe(1);
  });

  it("reports an invoice recognised as the same one (other file) as a duplicate", async () => {
    store.mockReset();
    store.mockResolvedValueOnce(imported("inv-9", "orig"));
    const out = await run([file("a.xml")]);
    expect(out.files[0]).toMatchObject({ status: "duplicate", duplicateOf: "orig" });
  });

  it("refuses documents that are not e-invoice files, per file", async () => {
    const out = await run([file("scan.pdf", fakePdf()), file("a.xml")]);
    expect(out.files[0]).toMatchObject({
      status: "refused",
      error: { code: "unsupported_file_type" },
    });
    expect(out.files[1]!.status).toBe("imported");
    expect(store).toHaveBeenCalledTimes(1);
  });

  it("opens a zip and imports its xml and p7m entries, naming them by the archive", async () => {
    const zip = buildZip([
      { name: "IT01_a.xml", data: XML },
      { name: "leggimi.txt", data: "ciao" },
      { name: "inner.zip", data: buildZip([{ name: "x.xml", data: XML }]) },
    ]);
    const out = await run([file("fatture.zip", zip)]);
    expect(out.files.map((f) => [f.name, f.entry ?? null, f.status])).toEqual([
      ["fatture.zip", "IT01_a.xml", "imported"],
      ["fatture.zip", "leggimi.txt", "ignored"],
      ["fatture.zip", "inner.zip", "refused"],
    ]);
    expect(out.files[2]!.error!.code).toBe("zip_entry_refused");
  });

  it("a zip with an invoice already imported reports it as a duplicate and imports the new one", async () => {
    store.mockReset();
    store
      .mockRejectedValueOnce(new ApiError(409, "already_uploaded", "x", { invoiceId: "old" }))
      .mockResolvedValueOnce(imported("inv-new"));
    const out = await run([
      file(
        "z.zip",
        buildZip([
          { name: "old.xml", data: XML },
          { name: "new.xml", data: XML + " " },
        ]),
      ),
    ]);
    expect(out.files.map((f) => f.status)).toEqual(["duplicate", "imported"]);
    expect(out.files[0]!.duplicateOf).toBe("old");
    expect(out.totals).toEqual({ imported: 1, duplicate: 1, refused: 0, ignored: 0 });
  });

  it("refuses a broken or too-big zip as one result", async () => {
    const out = await run([file("rotto.zip", "PK\u0003\u0004 non è uno zip")]);
    expect(out.files).toHaveLength(1);
    expect(out.files[0]).toMatchObject({ status: "refused", error: { code: "zip_unreadable" } });
  });

  it("takes at most 30 invoices per request and refuses the extras per file", async () => {
    const files = Array.from({ length: BATCH_MAX_INVOICES + 2 }, (_, i) => file(`f${i}.xml`));
    const out = await run(files);
    expect(store).toHaveBeenCalledTimes(BATCH_MAX_INVOICES);
    const extra = out.files.slice(BATCH_MAX_INVOICES);
    expect(extra.map((f) => f.error?.code)).toEqual(["batch_limit", "batch_limit"]);
    expect(extra[0]!.error!.message).toContain("massimo 30 per volta");
  });

  it("when the hourly limit is hit, says so and reports the rest as retry later, calling nothing more", async () => {
    store.mockReset();
    store
      .mockResolvedValueOnce(imported("inv-1"))
      .mockRejectedValueOnce(
        new ApiError(429, "rate_limited", "Troppi caricamenti nell'ultima ora. Riprova tra poco."),
      );
    const out = await run([file("a.xml"), file("b.xml"), file("c.xml")]);
    expect(out.files.map((f) => [f.status, f.error?.code ?? null])).toEqual([
      ["imported", null],
      ["refused", "rate_limited"],
      ["refused", "rate_limited"],
    ]);
    expect(out.files[2]!.error!.message).toContain("riprova più tardi");
    expect(store).toHaveBeenCalledTimes(2);
  });

  it("reports an unexpected failure for one file without its message and carries on", async () => {
    store.mockReset();
    store
      .mockRejectedValueOnce(new Error("secret detail"))
      .mockResolvedValueOnce(imported("inv-2"));
    const out = await run([file("a.xml"), file("b.xml")]);
    expect(out.files[0]).toMatchObject({ status: "refused", error: { code: "internal" } });
    expect(JSON.stringify(out)).not.toContain("secret detail");
    expect(reportError).toHaveBeenCalledOnce();
    expect(out.files[1]!.status).toBe("imported");
  });

  it("ignores the portal's metadata files and Mac junk in a zip, without using a slot", async () => {
    const zip = buildZip([
      { name: "IT01_a.xml", data: XML },
      { name: "IT01_a_metaDato.xml", data: XML },
      { name: "__MACOSX/._IT01_a.xml", data: "x" },
    ]);
    const out = await run([file("f.zip", zip)]);
    expect(out.files.map((f) => f.status)).toEqual(["imported", "ignored", "ignored"]);
    expect(out.totals).toEqual({ imported: 1, duplicate: 0, refused: 0, ignored: 2 });
    expect(store).toHaveBeenCalledTimes(1);
  });

  it("does not open a zip once the 30 slots are used: it is refused as over the limit", async () => {
    const files = Array.from({ length: BATCH_MAX_INVOICES }, (_, i) => file(`f${i}.xml`));
    // Not a valid zip: if it were opened it would be zip_unreadable.
    const out = await run([...files, file("altro.zip", "PK\u0003\u0004 garbage")]);
    expect(out.files.at(-1)).toMatchObject({ name: "altro.zip", error: { code: "batch_limit" } });
  });

  it("keeps the details of a refusal (field and line pointers)", async () => {
    store.mockReset();
    store.mockRejectedValueOnce(
      new ApiError(422, "xml_invalid_content", "Riga non valida.", [
        { line: 3, field: "x" },
      ] as never),
    );
    const out = await run([file("a.xml")]);
    expect(out.files[0]!.error).toMatchObject({
      code: "xml_invalid_content",
      details: [{ line: 3 }],
    });
  });
});
