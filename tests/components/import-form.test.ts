// @vitest-environment jsdom
import { createElement } from "react";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const apiUpload = vi.fn();
vi.mock("@/lib/api/client", async (original) => ({
  ...(await original<typeof import("@/lib/api/client")>()),
  apiUpload: (...args: unknown[]) => apiUpload(...args),
}));

import { UploadForm } from "@/app/(owner)/fatture/upload-form";

// Home-menu cleanup (founder 2026-11-29): the AdE batch import is the same form and the same picker as a single upload; the
// helper (tests/lib/invoices/upload-plan.test.ts) routes a .zip or several e-invoice files to POST /api/invoices/import.
const onUploaded = vi.fn();
beforeEach(() => {
  apiUpload.mockReset();
  onUploaded.mockReset();
});
afterEach(() => cleanup());

const pick = (...names: string[]) => {
  render(createElement(UploadForm, { onUploaded }));
  const input = screen.getByLabelText(/Carica PDF, foto, XML o ZIP/) as HTMLInputElement;
  fireEvent.change(input, {
    target: { files: names.map((n) => new File([new Uint8Array(10)], n)) },
  });
};
const send = async () => {
  await act(async () => {
    fireEvent.click(screen.getByRole("button", { name: "Carica" }));
  });
};

describe("UploadForm, the batch path", () => {
  it("keeps Carica disabled until files are chosen", () => {
    render(createElement(UploadForm, { onUploaded }));
    expect((screen.getByRole("button", { name: "Carica" }) as HTMLButtonElement).disabled).toBe(
      true,
    );
  });

  it("sends every file as a `file` part to the import endpoint and lists a result per file, in Italian", async () => {
    apiUpload.mockResolvedValue({
      ok: true,
      status: 200,
      data: {
        totals: { imported: 1, duplicate: 1, refused: 1 },
        files: [
          {
            name: "a.xml",
            entry: null,
            status: "imported",
            invoices: [{ id: "i1" }],
            duplicateOf: null,
            error: null,
          },
          {
            name: "z.zip",
            entry: "b.xml",
            status: "duplicate",
            invoices: [],
            duplicateOf: "i0",
            error: { code: "already_uploaded", message: "Questo file è già stato caricato." },
          },
          {
            name: "z.zip",
            entry: "c.xml",
            status: "refused",
            invoices: [],
            duplicateOf: null,
            error: { code: "batch_limit", message: "Troppe fatture: massimo 30 per volta." },
          },
        ],
      },
    });
    pick("a.xml", "z.zip");
    expect(screen.getByText("File scelto: 2 file scelti")).toBeTruthy();
    await send();
    const body = apiUpload.mock.calls[0]![1] as FormData;
    expect(body.getAll("file")).toHaveLength(2);
    expect(apiUpload.mock.calls[0]![0]).toBe("/api/invoices/import");
    expect(screen.getByText("Importate: 1. Già presenti: 1. Non importate: 1.")).toBeTruthy();
    expect(screen.getByText("z.zip › b.xml")).toBeTruthy();
    expect(screen.getByText("Troppe fatture: massimo 30 per volta.")).toBeTruthy();
    expect(screen.getAllByRole("link", { name: "Apri" })).toHaveLength(2);
    expect(onUploaded).toHaveBeenCalledOnce();
  });

  it("sends a single .zip to the import endpoint", async () => {
    apiUpload.mockResolvedValue({
      ok: true,
      status: 200,
      data: { totals: { imported: 0, duplicate: 0, refused: 0 }, files: [] },
    });
    pick("ade.zip");
    await send();
    expect(apiUpload.mock.calls[0]![0]).toBe("/api/invoices/import");
  });

  it("sends a single .xml to POST /api/invoices, as before", async () => {
    apiUpload.mockResolvedValue({ ok: false, status: 400, error: { code: "x", message: "x" } });
    pick("FT1.xml");
    await send();
    expect(apiUpload.mock.calls[0]![0]).toBe("/api/invoices");
  });

  it("refuses a PDF mixed with other files before any request, with one short line", () => {
    pick("a.xml", "b.pdf");
    expect(screen.getByRole("alert").textContent).toBe(
      "Più file insieme solo se XML, P7M o ZIP: un PDF o una foto alla volta.",
    );
    expect((screen.getByRole("button", { name: "Carica" }) as HTMLButtonElement).disabled).toBe(
      true,
    );
    expect(apiUpload).not.toHaveBeenCalled();
  });

  it("shows the server's message when the whole batch is refused", async () => {
    apiUpload.mockResolvedValue({
      ok: false,
      status: 413,
      error: { code: "payload_too_large", message: "Il file è troppo grande." },
    });
    pick("a.xml", "b.xml");
    await send();
    expect(screen.getByRole("alert").textContent).toBe("Il file è troppo grande.");
    expect(onUploaded).not.toHaveBeenCalled();
  });
});
