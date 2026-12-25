import { randomUUID } from "node:crypto";
import { Client, StreamableHTTPClientTransport } from "@modelcontextprotocol/client";
import type { SupabaseClient } from "@supabase/supabase-js";
import { beforeAll, describe, expect, it, vi } from "vitest";
import { createConnectorMcpHandler } from "@/server/connector/mcp";
import { seedLocation, seedReviewInvoice, seedSupplier } from "./helpers/invoices";
import { quoteUuid, runSql } from "./helpers/sql";
import { createStack, readStackEnv, type Stack } from "./helpers/stack";

// clock-pinned: the invoice date and the payment date are fixed past dates; nothing here compares them with the real clock

// The invoice tools of the Claude connector end to end (docs/plans/2026-12-24-mcp-invoice-writes.md): the MCP SDK client, the real /api/mcp handler and
// registry, and the real procedures, each step in its OWN database transaction as PostgREST runs it. pgTAP 474 runs in one transaction, so only this
// suite proves that a clean preview still matches at the commit (lead's addition 1: no generated id, time or sequence in the digest) and that the
// strict output schemas are what the SQL answers. The OAuth sign-in is not driven here: each RPC is made through psql with the claims a connector
// token carries (the pre-request guard is pgTAP 451's). The live connector is never called. Fake data only.
const env = readStackEnv();
const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError: (e: unknown) => reportError(e) }));

const ORIGIN = "https://app.example.test";
const CLIENT_ID = "client-claude";
const literal = (value: string) => `'${value.replaceAll("'", "''")}'`;

interface Reply {
  isError: boolean;
  body: {
    error?: string;
    blockers?: { code: string }[];
    data?: Record<string, unknown> & {
      preview: Record<string, unknown>;
      confirmation: string;
    };
  };
}

describe.skipIf(env === null)("connector invoice tools on the real stack", () => {
  let stack: Stack;
  let supplierId: string;
  let ingredientId: string;
  let authId: string;

  /** One RPC, one transaction (psql -c), as `authenticated` with the claims of a connector token. */
  const rpc = async (fn: string, args: Record<string, unknown>) => {
    const claims = {
      sub: authId,
      role: "authenticated",
      aal: "aal1",
      client_id: CLIENT_ID,
      connector: true,
      session_id: randomUUID(),
    };
    const params = Object.entries(args)
      .map(([k, v]) => `${k} => ${literal(typeof v === "string" ? v : JSON.stringify(v))}`)
      .join(", ");
    const out = runSql(
      `set local role authenticated; set local request.jwt.claims = ${literal(JSON.stringify(claims))}; select public.${fn}(${params})`,
    );
    return { data: JSON.parse(out.split("\n").at(-1)!), error: null };
  };

  async function call(name: string, args: Record<string, unknown>): Promise<Reply> {
    const mcp = createConnectorMcpHandler({
      verify: async () => ({
        token: "t",
        clientId: CLIENT_ID,
        scopes: [],
        expiresAt: Math.floor(Date.now() / 1000) + 3600,
        extra: { authId },
      }),
      clientFor: () => ({ rpc }) as unknown as SupabaseClient,
      env: { APP_ORIGIN: ORIGIN },
    });
    const client = new Client({ name: "int", version: "1.0.0" });
    await client.connect(
      new StreamableHTTPClientTransport(new URL(`${ORIGIN}/api/mcp`), {
        fetch: (url, init) => mcp(new Request(url, init)),
        requestInit: { headers: { Authorization: "Bearer t" } },
      }),
    );
    const result = await client.callTool({ name, arguments: args });
    const text = (result.content as { text: string }[])[0]!.text;
    return { isError: result.isError === true, body: JSON.parse(text) };
  }

  /** Both steps; the second must write exactly what the first showed. */
  async function write(name: string, args: Record<string, unknown>) {
    const first = await call(name, args);
    expect(first.body.error).toBeUndefined();
    const second = await call(name, { conferma: first.body.data!.confirmation });
    expect(second.body.error).toBeUndefined();
    expect(second.body.data).toEqual(first.body.data!.preview);
    return second.body.data!;
  }

  const invoice = () =>
    seedReviewInvoice(stack.admin, stack.tenantA.id, {
      supplierId,
      date: "2026-01-10",
      lines: [
        { description: "MANZO", ingredientId, qty: 2, unit: "kg", unitPrice: 10 },
        { description: "MANZO SCELTO", ingredientId, qty: 1, unit: "kg", unitPrice: 12.5 },
      ],
    });

  beforeAll(async () => {
    stack = await createStack(env!);
    const tenant = stack.tenantA;
    authId = tenant.owner.authId;
    supplierId = await seedSupplier(stack.admin, tenant.id);
    await seedLocation(stack.admin, tenant.id);
    const made = await stack.admin
      .from("ingredient")
      .insert({ tenant_id: tenant.id, name: "Manzo (demo)", base_unit: "kg" })
      .select("id")
      .single();
    expect(made.error).toBeNull();
    ingredientId = made.data!.id as string;
    // The switch, a verified factor and the grant, as the consent page leaves them.
    const t = quoteUuid(tenant.id);
    const a = quoteUuid(authId);
    runSql(
      `insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at, secret)
         select gen_random_uuid(), ${a}, 'connector-int', 'totp', 'verified', now(), now(), 'fake'
          where not exists (select 1 from auth.mfa_factors where user_id = ${a} and status = 'verified');
       insert into public.tenant_connector_event (tenant_id, enabled, created_by)
         select ${t}, true, id from public.app_user where tenant_id = ${t} and auth_id = ${a};
       insert into public.connector_grant (tenant_id, auth_id, app_user_id, client_id, client_name, expires_at, consent_version)
         select ${t}, ${a}, id, '${CLIENT_ID}', 'Claude', now() + interval '1 day', 2 from public.app_user where tenant_id = ${t} and auth_id = ${a}`,
    );
  });

  it("corrects, approves and pays two invoices, each step in a fresh transaction", async () => {
    for (let round = 0; round < 2; round += 1) {
      const id = await invoice();
      const detail = await call("fattura_dettaglio", { id });
      expect(detail.body.error).toBeUndefined();
      const lines = detail.body.data!.lines as { lineId: string }[];
      expect(lines).toHaveLength(2);

      const corrected = await write("correggi_fattura", {
        invoiceId: id,
        competenceMonth: "2026-02-01",
        lines: [{ lineId: lines[0]!.lineId, lotCode: `L${round}`, reviewed: true }],
      });
      expect(corrected.lineChanges).toHaveLength(1);
      const approved = await write("approva_fattura", { invoiceId: id });
      expect(approved).toMatchObject({ location: "Cella", toPay: { amount: 35.75 } });
      expect(approved.lines).toMatchObject([
        { ingredient: "Manzo (demo)", receivedQty: 2, unitCostEur: 10 },
        { ingredient: "Manzo (demo)", receivedQty: 1, unitCostEur: 12.5 },
      ]);
      const paid = await write("segna_pagata", { invoiceId: id, paidOn: "2026-02-10" });
      expect(paid).toMatchObject({ fromStatus: "open", toStatus: "paid", amount: 35.75 });

      const stored = await stack.admin
        .from("payable")
        .select("status, paid_on")
        .eq("invoice_id", id);
      expect(stored.data).toEqual([{ status: "paid", paid_on: "2026-02-10" }]);
      const lots = await stack.admin
        .from("raw_lot")
        .select("id", { count: "exact" })
        .in(
          "invoice_line_id",
          lines.map((l) => l.lineId),
        );
      expect(lots.count).toBe(2);
    }
    expect(reportError).not.toHaveBeenCalled();
  });

  it("refuses a commit when the invoice changed in between, and writes nothing", async () => {
    const id = await invoice();
    const first = await call("approva_fattura", { invoiceId: id });
    runSql(`update public.invoice_line set lot_code = 'X' where invoice_id = ${quoteUuid(id)}`);
    const second = await call("approva_fattura", { conferma: first.body.data!.confirmation });
    expect(second.body.error).toBe("invoice_changed");
    const row = await stack.admin.from("invoice").select("status").eq("id", id).single();
    expect(row.data).toEqual({ status: "review" });
  });

  it("a second commit of the same preview posts nothing", async () => {
    const id = await invoice();
    const first = await call("approva_fattura", { invoiceId: id });
    const conferma = first.body.data!.confirmation;
    const codes = [
      await call("approva_fattura", { conferma }),
      await call("approva_fattura", { conferma }),
    ].map((r) => r.body.error ?? "ok");
    expect(codes).toEqual(["ok", "confirmation_invalid"]);
  });

  it("a blocked approval lists its blockers", async () => {
    const id = await invoice();
    runSql(`update public.invoice set gross_total = 99 where id = ${quoteUuid(id)}`);
    const reply = await call("approva_fattura", { invoiceId: id });
    expect(reply.isError).toBe(true);
    expect(reply.body.blockers?.map((b) => b.code)).toEqual(["total_mismatch"]);
  });
});
