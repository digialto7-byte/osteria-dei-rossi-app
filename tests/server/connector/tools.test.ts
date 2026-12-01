import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { z } from "zod";
import { bookingInput, CONNECTOR_TOOLS, SERVER_INSTRUCTIONS } from "@/server/connector/tools";

// MCP plan §4.1, §4.4 and §13.3: the registry is the SQL's tool list, each read's input keys are the keys connector_dispatch accepts, and every text
// is a static constant (a snapshot: a change is a reviewed change).
const MIGRATIONS = join(process.cwd(), "supabase/migrations");
const sql = (file: string) => readFileSync(join(MIGRATIONS, file), "utf8");

function sqlTools(): string[] {
  const body =
    /function app\.connector_tools\(\)[\s\S]*?array\[([\s\S]*?)\]/.exec(
      sql("20261208102300_connector_catalogue_write.sql"),
    )?.[1] ?? "";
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
  return out;
}

const shapeKeys = (schema: z.ZodType): string[] => {
  const shape = (schema as unknown as { shape?: Record<string, unknown> }).shape;
  return Object.keys(shape ?? {}).sort();
};

describe("the connector tool registry", () => {
  it("is exactly app.connector_tools(), in its order", () => {
    expect(CONNECTOR_TOOLS.map((t) => t.name)).toEqual(sqlTools());
    expect(sqlTools()).toHaveLength(20);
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
    for (const tool of CONNECTOR_TOOLS.filter((t) => t.kind === "write")) {
      const keys = Object.keys((tool.input as unknown as { shape: Record<string, unknown> }).shape)
        .filter((k) => k !== "conferma")
        .sort();
      expect([tool.name, keys]).toEqual([tool.name, allowed.get(tool.name)]);
    }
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
