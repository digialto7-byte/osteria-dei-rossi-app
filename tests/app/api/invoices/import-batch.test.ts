import { beforeEach, describe, expect, it, vi } from "vitest";
import { ApiError } from "@/lib/api/errors";
import { claimsFor, fakeSupabase, type FakeSupabase } from "../../../helpers/fake-supabase";
import { buildZip } from "../../../fixtures/fatturapa/build-zip";

let client: FakeSupabase;
const store = vi.fn();
vi.mock("@/lib/supabase/server", () => ({ createSupabaseServerClient: async () => client }));
vi.mock("@/lib/observability/report", () => ({ reportError: vi.fn() }));
vi.mock("@/server/invoices/xml-upload", () => ({
  storeXmlUpload: (...a: unknown[]) => store(...a),
}));

const route = await import("@/app/api/invoices/import/route");
const XML = '<?xml version="1.0"?><p:FatturaElettronica versione="FPR12"/>';

function post(
  parts: [string, string | Uint8Array, string?][],
  headers: Record<string, string> = {},
) {
  const form = new FormData();
  for (const [field, data, name] of parts) {
    form.append(field, new File([data as BlobPart], name ?? "a.xml", { type: "application/xml" }));
  }
  return new Request("http://localhost:3000/api/invoices/import", {
    method: "POST",
    headers: { origin: "http://localhost:3000", "content-length": "1000", ...headers },
    body: form,
  });
}

beforeEach(() => {
  store.mockReset();
  let n = 0;
  store.mockImplementation(async () => ({
    invoice: { id: `i${++n}` },
    invoices: [{ id: `i${n}`, status: "review", duplicateOf: null }],
  }));
  client = fakeSupabase({ claims: claimsFor("owner"), results: {} });
});

describe("POST /api/invoices/import", () => {
  it("answers 200 with a result per file for several files and a zip", async () => {
    const zip = buildZip([
      { name: "z1.xml", data: XML },
      { name: "old.xml", data: XML + " " },
    ]);
    store.mockReset();
    store
      .mockResolvedValueOnce({ invoice: { id: "a" }, invoices: [{ id: "a", duplicateOf: null }] })
      .mockRejectedValueOnce(new ApiError(409, "already_uploaded", "x", { invoiceId: "first" }))
      .mockResolvedValueOnce({ invoice: { id: "c" }, invoices: [{ id: "c", duplicateOf: null }] });
    const response = await route.POST(
      post([
        ["file", XML, "a.xml"],
        ["file", zip, "tutte.zip"],
      ]),
    );
    expect(response.status).toBe(200);
    const body = await response.json();
    expect(body.files.map((f: { status: string }) => f.status)).toEqual([
      "imported",
      "duplicate",
      "imported",
    ]);
    expect(body.totals).toEqual({ imported: 2, duplicate: 1, refused: 0, ignored: 0 });
  });

  it.each(["waiter", "chef"])("answers 403 for a %s before importing anything", async (role) => {
    client = fakeSupabase({ claims: claimsFor(role), results: {} });
    const response = await route.POST(post([["file", XML]]));
    expect(response.status).toBe(403);
    expect(store).not.toHaveBeenCalled();
  });

  it("answers 403 invalid_origin for a foreign Origin", async () => {
    const response = await route.POST(post([["file", XML]], { origin: "https://evil.example" }));
    expect(response.status).toBe(403);
    expect(store).not.toHaveBeenCalled();
  });

  it("answers 413 when the body is over the limit", async () => {
    const response = await route.POST(post([["file", XML]], { "content-length": "99999999" }));
    expect(response.status).toBe(413);
  });

  it("answers 400 for a part that is not named file", async () => {
    const response = await route.POST(post([["altro", XML]]));
    expect(response.status).toBe(400);
  });
});
