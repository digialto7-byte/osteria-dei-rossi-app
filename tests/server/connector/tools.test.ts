import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { z } from "zod";
import {
  BLOCKER_TEXTS,
  bookingInput,
  CONNECTOR_TOOLS,
  invoiceApproveInput,
  invoiceCorrectInput,
  invoiceLineInput,
  invoicePaidInput,
  SERVER_INSTRUCTIONS,
} from "@/server/connector/tools";
import { TOOL_CODES } from "@/server/connector/mcp";
import { linePatchBody } from "@/server/invoices/review-schemas";

// MCP plan §4.1, §4.4 and §13.3: the registry is the SQL's tool list, each read's input keys are the keys connector_dispatch accepts, and every text
// is a static constant (a snapshot: a change is a reviewed change).
const MIGRATIONS = join(process.cwd(), "supabase/migrations");
const sql = (file: string) => readFileSync(join(MIGRATIONS, file), "utf8");
const INVOICE = "20261224100000_connector_invoice_write.sql";

function sqlTools(): string[] {
  const body =
    /function app\.connector_tools\(\)[\s\S]*?array\[([\s\S]*?)\]/.exec(sql(INVOICE))?.[1] ?? "";
  return [...body.matchAll(/'([a-z_]+)'/g)].map((m) => m[1]!);
}

function dispatchKeys(): Map<string, string[]> {
  const text = sql("20261208101800_connector_reads.sql");
  const out = new Map<string, string[]>();
  for (const m of text.matchAll(
    /when '([a-z_]+)' then\s+a := app\.connector_args\(p_args, '\{([^}]*)\}'\)/g,
  ))
    out.set(
      m[1]!,
      m[2]!
        .split(",")
        .filter((k) => k.length > 0)
        .sort(),
    );
  // ricette (plan §14): its own reader, app.connector_ricette, takes the keys.
  const ricette =
    /function app\.connector_ricette[\s\S]*?app\.connector_args\(p_args, '\{([^}]*)\}'\)/.exec(
      sql("20261208102300_connector_catalogue_write.sql"),
    );
  out.set(
    "ricette",
    (ricette?.[1] ?? "")
      .split(",")
      .filter((k) => k.length > 0)
      .sort(),
  );
  const detail =
    /function app\.connector_invoice_detail[\s\S]*?app\.connector_args\(p_args, '\{([^}]*)\}'\)/.exec(
      sql(INVOICE),
    );
  out.set("fattura_dettaglio", (detail?.[1] ?? "").split(",").sort());
  return out;
}

const shapeKeys = (schema: z.ZodType): string[] => {
  const shape = (schema as unknown as { shape?: Record<string, unknown> }).shape;
  return Object.keys(shape ?? {}).sort();
};

describe("the connector tool registry", () => {
  it("is exactly app.connector_tools(), in its order", () => {
    expect(CONNECTOR_TOOLS.map((t) => t.name)).toEqual(sqlTools());
    expect(sqlTools()).toHaveLength(24);
  });

  it("gives each read exactly the argument keys connector_dispatch accepts", () => {
    const keys = dispatchKeys();
    for (const tool of CONNECTOR_TOOLS.filter((t) => t.kind === "read"))
      expect([tool.name, shapeKeys(tool.input)]).toEqual([tool.name, keys.get(tool.name)]);
  });

  it("gives each catalogue write exactly the body keys app.connector_write_body accepts (plus conferma)", () => {
    const text = sql("20261208102300_connector_catalogue_write.sql");
    const fn = text.slice(
      text.indexOf("create function app.connector_write_body"),
      text.indexOf("create function app.create_ingredient"),
    );
    const list = (src: string) => [...src.matchAll(/'([A-Za-z]+)'/g)].map((m) => m[1]!);
    const content = list(/v_content text\[\] := array\[([\s\S]*?)\]/.exec(fn)![1]!);
    const allowed = new Map<string, string[]>();
    for (const m of fn.matchAll(
      /when '([a-z_]+)' then\s+v_allowed := array\[([^\]]*)\](\s*\|\| v_content)?/g,
    ))
      allowed.set(m[1]!, [...list(m[2]!), ...(m[3] ? content : [])].sort());
    expect([...allowed.keys()].sort()).toEqual([
      "crea_ingrediente",
      "crea_ricetta",
      "nuova_versione_ricetta",
      "prezzo_ingrediente",
    ]);
    for (const tool of CONNECTOR_TOOLS.filter((t) => allowed.has(t.name))) {
      const keys = Object.keys((tool.input as unknown as { shape: Record<string, unknown> }).shape)
        .filter((k) => k !== "conferma")
        .sort();
      expect([tool.name, keys]).toEqual([tool.name, allowed.get(tool.name)]);
    }
  });

  it("gives each invoice write, its header, lines and pack exactly the keys app.connector_invoice_body accepts", () => {
    const text = sql(INVOICE);
    const fn = text.slice(
      text.indexOf("create function app.connector_invoice_body"),
      text.indexOf("create function app.connector_digest"),
    );
    // In source order: the correction, its header, a line, a pack, the approval, the payment.
    const specs = [...fn.matchAll(/'(\{"[^']*\})'\)/g)].map((m) =>
      Object.keys(JSON.parse(m[1]!) as object).sort(),
    );
    const shape = (s: unknown) => (s as { shape: Record<string, z.ZodType> }).shape;
    const inner = (s: z.ZodType) => shape((s as unknown as { unwrap: () => unknown }).unwrap());
    const keys = (s: Record<string, unknown>) =>
      Object.keys(s)
        .filter((k) => k !== "conferma")
        .sort();
    expect(specs).toEqual([
      keys(shape(invoiceCorrectInput)),
      keys(inner(shape(invoiceCorrectInput).header!)),
      keys(shape(invoiceLineInput)),
      keys(inner(shape(invoiceLineInput).pack!)),
      keys(shape(invoiceApproveInput)),
      keys(shape(invoicePaidInput)),
    ]);
    // And a line is the review route's patch: the same fields, plus the line it is about.
    expect(keys(shape(invoiceLineInput))).toEqual(
      ["lineId", ...Object.keys(shape(linePatchBody))].sort(),
    );
  });

  it("knows every code app.connector_write_code answers and every blocker of app.approval_blockers", () => {
    const text = sql(INVOICE);
    const code = text.slice(
      text.indexOf("function app.connector_write_code"),
      text.indexOf("function app.connector_write_refusal"),
    );
    const literal = [...code.matchAll(/then '([a-z_]+)'/g)].map((m) => m[1]!);
    const through = [...code.matchAll(/p_message in \(([^)]*)\) then p_message/g)].flatMap((m) =>
      [...m[1]!.matchAll(/'([a-z_]+)'/g)].map((x) => x[1]!),
    );
    expect(through).toHaveLength(14);
    for (const c of [...literal, ...through, "reconsent_required"]) expect(TOOL_CODES).toContain(c);

    const blockers = sql("20261212100000_extraction_credit_note_and_error_detail.sql");
    const fn = blockers.slice(
      blockers.indexOf("function app.approval_blockers"),
      blockers.indexOf("-- Competence month."),
    );
    const raised = [...fn.matchAll(/'code', '([a-z_]+)'/g)].map((m) => m[1]!);
    for (const c of [
      ...raised,
      "duplicate_invoice",
      "duplicate_warning",
      "no_location",
      "location_required",
      "location_not_found",
    ])
      expect(Object.keys(BLOCKER_TEXTS)).toContain(c);
  });

  it("has strict inputs: an extra key is refused", () => {
    for (const tool of CONNECTOR_TOOLS)
      expect(tool.input.safeParse({ extra: "x" }).success).toBe(false);
  });

  it("says, for disponibilita, that the basis is staff and onlineSlots are informational only", () => {
    const description = CONNECTOR_TOOLS.find((t) => t.name === "disponibilita")!.description;
    expect(description).toContain('"staff"');
    expect(description).toMatch(/onlineSlots[^.]*per informazione/);
  });

  it("tells Claude to show the preview and wait for an explicit OK before the booking's second step", () => {
    const description = CONNECTOR_TOOLS.find((t) => t.name === "crea_prenotazione")!.description;
    expect(description).toMatch(/anteprima/);
    expect(description).toMatch(/OK esplicito/);
  });

  it("descriptions, titles and the server instructions are the reviewed constants", () => {
    expect({
      instructions: SERVER_INSTRUCTIONS,
      tools: CONNECTOR_TOOLS.map((t) => ({
        name: t.name,
        title: t.title,
        description: t.description,
      })),
    }).toMatchSnapshot();
  });

  it("never builds a text from data: no template placeholder in any description", () => {
    for (const tool of CONNECTOR_TOOLS) expect(tool.description).not.toMatch(/\$\{|\{[a-z]+\}/);
  });
});

describe("invoice write inputs", () => {
  const ID = "00000000-0000-4000-8000-000000000001";
  const LINE = "00000000-0000-4000-9000-000000000011";
  const okFor = (schema: z.ZodType, value: unknown) => schema.safeParse(value).success;

  it("take step 1's fields or conferma alone, never a mix or nothing", () => {
    const conferma = "abcdefghijk.0123";
    expect(okFor(invoiceApproveInput, { invoiceId: ID })).toBe(true);
    expect(okFor(invoicePaidInput, { invoiceId: ID, paidOn: "2026-01-10" })).toBe(true);
    expect(okFor(invoicePaidInput, { invoiceId: ID })).toBe(false);
    expect(okFor(invoiceCorrectInput, { invoiceId: ID })).toBe(false);
    for (const schema of [invoiceCorrectInput, invoiceApproveInput, invoicePaidInput]) {
      expect(okFor(schema, { conferma })).toBe(true);
      expect(okFor(schema, { invoiceId: ID, conferma })).toBe(false);
      expect(okFor(schema, {})).toBe(false);
    }
  });

  it("correct by id only, within the app's bounds, and refuse an empty or repeated change", () => {
    const fix = (over: object) => okFor(invoiceCorrectInput, { invoiceId: ID, ...over });
    expect(fix({ header: { number: "FT 1", grossTotal: 12.5 } })).toBe(true);
    expect(fix({ competenceMonth: null })).toBe(true);
    expect(fix({ lines: [{ lineId: LINE, qty: 1, ingredientId: null }] })).toBe(true);
    for (const bad of [
      { header: {} },
      { header: { status: "approved" } },
      { competenceMonth: "2026-01-15" },
      { utilityBill: true },
      { supplierId: "Fornitore Demo" },
      { lines: [] },
      { lines: [{ lineId: LINE }] },
      { lines: [{ lineId: LINE, ingredient: "Manzo" }] },
      { lines: [{ lineId: LINE, qty: 1.23456 }] },
      { lines: [{ lineId: LINE, qty: 1_000_001 }] },
      {
        lines: [
          { lineId: LINE, qty: 1 },
          { lineId: LINE, qty: 2 },
        ],
      },
    ])
      expect(fix(bad)).toBe(false);
  });

  it("have no reversal, amount or force", () => {
    expect(okFor(invoicePaidInput, { invoiceId: ID, paidOn: "2026-01-10", reversal: true })).toBe(
      false,
    );
    expect(okFor(invoicePaidInput, { invoiceId: ID, paidOn: "2026-01-10", amount: 1 })).toBe(false);
    expect(okFor(invoiceApproveInput, { invoiceId: ID, force: true })).toBe(false);
  });
});

describe("crea_prenotazione input", () => {
  const six = {
    date: "2026-12-01",
    time: "20:00",
    serviceKey: "cena",
    party: 4,
    name: "Ospite",
    phone: "+39 333 1234567",
  };

  it("takes the six fields of step 1, or only conferma for step 2", () => {
    expect(bookingInput.safeParse(six).success).toBe(true);
    expect(bookingInput.safeParse({ conferma: "abcdefghijk.0123" }).success).toBe(true);
  });

  it("refuses a mix, a missing field, an extra key (no notes or e-mail) and an empty call", () => {
    expect(bookingInput.safeParse({ ...six, conferma: "abcdefghijk.0123" }).success).toBe(false);
    const { phone: _p, ...five } = six;
    expect(bookingInput.safeParse(five).success).toBe(false);
    expect(bookingInput.safeParse({ ...six, notes: "x" }).success).toBe(false);
    expect(bookingInput.safeParse({ ...six, email: "a@example.test" }).success).toBe(false);
    expect(bookingInput.safeParse({}).success).toBe(false);
  });

  it("checks party 1 to 99 and the time format", () => {
    expect(bookingInput.safeParse({ ...six, party: 0 }).success).toBe(false);
    expect(bookingInput.safeParse({ ...six, party: 100 }).success).toBe(false);
    expect(bookingInput.safeParse({ ...six, time: "8:00" }).success).toBe(false);
  });
});
