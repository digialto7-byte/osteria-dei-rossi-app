// @vitest-environment jsdom
import { createElement } from "react";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const apiUpload = vi.fn();
vi.mock("@/lib/api/client", async (original) => ({
  ...(await original<typeof import("@/lib/api/client")>()),
  apiUpload: (...args: unknown[]) => apiUpload(...args),
}));

import { ImportForm } from "@/app/(owner)/fatture/import-form";

const onImported = vi.fn();
beforeEach(() => {
  apiUpload.mockReset();
  onImported.mockReset();
});
afterEach(() => cleanup());

const pick = (...names: string[]) => {
  render(createElement(ImportForm, { onImported }));
  const input = screen.getByLabelText(/Scegli i file XML, P7M o ZIP/) as HTMLInputElement;
  fireEvent.change(input, {
    target: { files: names.map((n) => new File([new Uint8Array(10)], n)) },
  });
};
const send = async () => {
  await act(async () => {
    fireEvent.click(screen.getByRole("button", { name: "Importa" }));
  });
};

describe("ImportForm", () => {
  it("keeps Importa disabled until files are chosen", () => {
    render(createElement(ImportForm, { onImported }));
    expect((screen.getByRole("button", { name: "Importa" }) as HTMLButtonElement).disabled).toBe(
      true,
    );
  });

  it("sends every file as a `file` part and lists a result per file, in Italian", async () => {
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
    await send();
    const body = apiUpload.mock.calls[0]![1] as FormData;
    expect(body.getAll("file")).toHaveLength(2);
    expect(apiUpload.mock.calls[0]![0]).toBe("/api/invoices/import");
    expect(screen.getByText("Importate: 1. Già presenti: 1. Non importate: 1.")).toBeTruthy();
    expect(screen.getByText("z.zip › b.xml")).toBeTruthy();
    expect(screen.getByText("Troppe fatture: massimo 30 per volta.")).toBeTruthy();
    expect(screen.getAllByRole("link", { name: "Apri" })).toHaveLength(2);
    expect(onImported).toHaveBeenCalledOnce();
  });

  it("shows the server's message when the whole request is refused", async () => {
    apiUpload.mockResolvedValue({
      ok: false,
      status: 413,
      error: { code: "payload_too_large", message: "Il file è troppo grande." },
    });
    pick("a.xml");
    await send();
    expect(screen.getByRole("alert").textContent).toBe("Il file è troppo grande.");
    expect(onImported).not.toHaveBeenCalled();
  });
});
