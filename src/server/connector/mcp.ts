import type { SupabaseClient } from "@supabase/supabase-js";
import type { CallToolResult, McpServer } from "@modelcontextprotocol/server";
import { createMcpHandler, withMcpAuth } from "mcp-handler";
import { z } from "zod";
import { readAppOrigin } from "@/lib/env";
import { reportError } from "@/lib/observability/report";
import { createSupabaseBearerClient } from "@/lib/supabase/bearer";
import { MAX_RESULT_CHARS, sanitiseValue } from "./sanitise";
import {
  blockerList,
  CONNECTOR_TOOLS,
  SERVER_INSTRUCTIONS,
  type BookingInput,
  type ConnectorTool,
  type WriteTool,
} from "./tools";
import { verifyConnectorToken, type ConnectorAuthInfo } from "./verify";

/** The path of the RFC 9728 metadata of /api/mcp (path form, plan §3). */
export const RESOURCE_METADATA_PATH = "/.well-known/oauth-protected-resource/api/mcp";

/** The closed set of refusal codes a tool can answer (plan §4.1, §13.4 and §14.2); anything else becomes `internal`. */
export const TOOL_CODES = [
  "connector_disabled",
  "connector_not_granted",
  "connector_grant_expired",
  "rate_limited",
  "forbidden",
  "invalid_request",
  "not_found",
  "confirmation_invalid",
  "slot_unavailable",
  "name_taken",
  "version_conflict",
  "drink_not_ingredient",
  "reconsent_required",
  "invoice_changed",
  "approval_blocked",
  "invoice_not_editable",
  "no_payable",
  "already_paid",
  "paid_on_future",
  "correction_makes_duplicate",
  "mapping_conflict",
  "result_too_large",
  "supplier_required",
  "pack_required",
  "cost_centre_required",
  "non_stock_has_ingredient",
  "line_split",
  "split_child_locked",
  "not_mapped",
  "credit_qty_exceeds_qty",
  "ingredient_merged",
  "internal",
] as const;
export type ToolCode = (typeof TOOL_CODES)[number];

/** The fixed Italian text of each code (plan §4.1: database messages are never passed through). */
export const TOOL_MESSAGES: Record<ToolCode, string> = {
  connector_disabled:
    "Il collegamento a Claude è spento per questo locale: il titolare o l'amministratore può accenderlo in Costì › Impostazioni.",
  connector_not_granted:
    "Questo collegamento non è attivo: ricollega Costì in Claude (Customize › Connectors).",
  connector_grant_expired:
    "Il collegamento è scaduto: rinnova il collegamento in Costì › Impostazioni › Collegamento a Claude.",
  rate_limited: "Troppe richieste in poco tempo: riprova tra qualche minuto.",
  forbidden: "Operazione non consentita per il tuo ruolo.",
  invalid_request: "Richiesta non valida: controlla i parametri.",
  not_found: "Non trovato.",
  confirmation_invalid:
    "Il codice di conferma non è valido o è scaduto: ripeti il primo passo per una nuova anteprima.",
  slot_unavailable:
    "Quell'orario non è prenotabile (data passata o fuori dal servizio): scegli un altro orario.",
  name_taken: "Esiste già un ingrediente o una ricetta con questo nome: scegline un altro.",
  version_conflict:
    "La ricetta è cambiata nel frattempo: rileggila con ricette e prepara di nuovo la nuova versione.",
  drink_not_ingredient:
    "Una bevanda per la rivendita (es. Coca Cola, vino da carta) non può essere un ingrediente: togli quella riga o usa un ingrediente da cucina.",
  // Invoice tools (docs/plans/2026-12-24-mcp-invoice-writes.md), «da approvare»; from supplier_required on, the review screen's own texts.
  reconsent_required:
    "Per le fatture serve un nuovo consenso: in Costì › Impostazioni › Collegamento a Claude premi «Revoca» sul tuo collegamento, poi ricollega Costì in Claude.",
  invoice_changed:
    "La fattura (o i dati collegati) è cambiata dopo l'anteprima: non ho scritto nulla. Rileggila con fattura_dettaglio e ripeti il primo passo.",
  approval_blocked: "La fattura non si può ancora approvare: ecco i motivi.",
  invoice_not_editable:
    "La fattura non è in revisione (già approvata, rifiutata o doppione): da qui non si può cambiare.",
  no_payable: "Questa fattura non ha ancora un pagamento: va prima approvata.",
  already_paid: "Questa fattura risulta già pagata. Per correggere il pagamento usa l'app.",
  paid_on_future: "La data del pagamento non può essere nel futuro.",
  correction_makes_duplicate:
    "Con questi dati la fattura diventa un doppione di un'altra (vedi lookAlike) e il resto della correzione non si può applicare: non ho scritto nulla. Controlla fornitore, numero e data.",
  mapping_conflict:
    "Per questo ingrediente c'è già un altro articolo preferito del fornitore: sistema l'abbinamento nell'app.",
  result_too_large:
    "Il risultato è troppo lungo da mostrare qui: restringi la richiesta o usa l'app.",
  supplier_required: "Collega prima il fornitore: gli abbinamenti sono per fornitore.",
  pack_required: "Indica la confezione: l'unità della riga non basta a calcolare la quantità.",
  cost_centre_required: "Una riga non a magazzino richiede un centro di costo.",
  non_stock_has_ingredient: "Una riga non a magazzino non può avere un ingrediente.",
  line_split: "La riga è divisa: modifica le sue parti o annulla la divisione.",
  split_child_locked: "Quantità e importi di una parte sono fissati dalla divisione.",
  not_mapped: "Abbina prima la riga a un ingrediente.",
  credit_qty_exceeds_qty: "La quantità resa non può superare la quantità della riga.",
  ingredient_merged:
    "Questo ingrediente è stato unito a un altro: scegli quello che lo sostituisce.",
  internal: "Errore interno: riprova tra poco.",
};

const reply = z.union([
  z.strictObject({ ok: z.literal(true), data: z.unknown() }),
  // approval_blocked and correction_makes_duplicate carry the blockers: codes of a closed list, line ids and the look-alike.
  z.strictObject({ ok: z.literal(false), code: z.string(), blockers: blockerList.optional() }),
]);

export interface McpDeps {
  verify: (token: string | undefined) => Promise<ConnectorAuthInfo | undefined>;
  clientFor: (token: string) => SupabaseClient;
  env: Record<string, string | undefined>;
}

const DEFAULT_DEPS: McpDeps = {
  verify: (token) => verifyConnectorToken(token),
  clientFor: (token) => createSupabaseBearerClient(token),
  env: process.env,
};

function toolError(code: ToolCode, blockers?: z.infer<typeof blockerList>): CallToolResult {
  const body = {
    error: code,
    message: TOOL_MESSAGES[code],
    ...(blockers === undefined ? {} : { blockers: sanitiseValue(blockers) }),
  };
  return { isError: true, content: [{ type: "text", text: JSON.stringify(body) }] };
}

/**
 * The result envelope; every string goes through the sanitiser. `verbatim` names top-level keys whose value the tool's data schema already
 * pinned to an inert alphabet (the booking confirmation: base64url "." hex); they are passed whole, because the 300-character cap would cut
 * the token and every commit would then fail as confirmation_invalid (live smoke, 2026-11-29).
 */
function toolData(data: unknown, verbatim: readonly string[] = []): CallToolResult {
  const clean = sanitiseValue(data);
  if (
    verbatim.length > 0 &&
    typeof data === "object" &&
    data !== null &&
    typeof clean === "object" &&
    clean !== null
  ) {
    for (const key of verbatim) {
      const value = (data as Record<string, unknown>)[key];
      if (typeof value === "string") (clean as Record<string, unknown>)[key] = value;
    }
  }
  const structured = { data: clean };
  const text = JSON.stringify(structured);
  if (text.length > MAX_RESULT_CHARS) return toolError("result_too_large");
  return { content: [{ type: "text", text }], structuredContent: structured };
}

const asCode = (code: string): ToolCode =>
  (TOOL_CODES as readonly string[]).includes(code) ? (code as ToolCode) : "internal";

/** A PostgREST error of the RPC itself (the pre-request guard raises 42501 with a fixed code text). Never the database message. */
function rpcErrorCode(error: { code?: string; message?: string }): ToolCode {
  if (error.code === "42501") {
    return error.message === "connector_not_granted" ? "connector_not_granted" : "forbidden";
  }
  // SP5 (PR 3, lead §11 a): the venue's plan lacks the module (in enforce), e.g. the booking tool without reservations. Expected, so not reported.
  if (error.code === "P0001" && error.message === "feature_disabled") return "forbidden";
  return "internal";
}

/** One RPC, then the reply envelope, then the tool's data schema (a mismatch is reported by path and issue code only). */
async function callRpc(
  supabase: SupabaseClient,
  fn: string,
  args: Record<string, unknown>,
  tool: string,
  data?: z.ZodType,
  verbatim: readonly string[] = [],
): Promise<CallToolResult> {
  const { data: raw, error } = await supabase.rpc(fn, args);
  if (error) {
    const code = rpcErrorCode(error);
    if (code === "internal")
      reportError(new Error(`connector: ${fn} failed (${error.code ?? "no_code"})`));
    return toolError(code);
  }
  const envelope = reply.safeParse(raw);
  if (!envelope.success) {
    reportError(new Error(`connector: ${fn} reply rejected`));
    return toolError("internal");
  }
  if (!envelope.data.ok) return toolError(asCode(envelope.data.code), envelope.data.blockers);
  if (data === undefined) return toolData(envelope.data.data);
  const parsed = data.safeParse(envelope.data.data);
  if (!parsed.success) {
    const where = parsed.error.issues
      .slice(0, 5)
      .map((issue) => `${issue.code}@${issue.path.join(".") || "(root)"}`)
      .join(", ");
    reportError(new Error(`connector: ${tool} data rejected: ${where}`));
    return toolError("internal");
  }
  return toolData(parsed.data, verbatim);
}

/** The booking tool's two steps (plan §13.1): without `conferma` only prepare is called (read-only), with it only commit. */
async function callBooking(supabase: SupabaseClient, input: BookingInput): Promise<CallToolResult> {
  if (input.conferma !== undefined) {
    return callRpc(
      supabase,
      "connector_booking_commit",
      { p_token: input.conferma },
      "crea_prenotazione",
      bookingCommitData,
    );
  }
  const body = {
    date: input.date,
    time: input.time,
    serviceKey: input.serviceKey,
    party: input.party,
    name: input.name,
    phone: input.phone,
  };
  return callRpc(
    supabase,
    "connector_booking_prepare",
    { p_body: body },
    "crea_prenotazione",
    bookingPrepareData,
    ["confirmation"],
  );
}

export const bookingPrepareData = z.strictObject({
  preview: z.strictObject({
    date: z.iso.date(),
    time: z.string(),
    serviceKey: z.string(),
    serviceName: z.string().nullable(),
    party: z.number().int(),
    name: z.string(),
  }),
  slotFree: z.boolean(),
  expiresAt: z.string(),
  confirmation: z
    .string()
    .max(4096)
    .regex(/^[A-Za-z0-9_-]+\.[0-9a-f]{64}$/),
});

/** A catalogue or invoice write's two steps (plan §14): without `conferma` only prepare (the procedure runs and is rolled back; nothing is written), with it only commit. */
async function callWrite(
  supabase: SupabaseClient,
  tool: WriteTool,
  input: Record<string, unknown>,
): Promise<CallToolResult> {
  if (input.conferma !== undefined) {
    return callRpc(
      supabase,
      "connector_write_commit",
      { p_tool: tool.name, p_token: input.conferma },
      tool.name,
      tool.data,
    );
  }
  const body = Object.fromEntries(Object.entries(input).filter(([, v]) => v !== undefined));
  return callRpc(
    supabase,
    "connector_write_prepare",
    { p_tool: tool.name, p_body: body },
    tool.name,
    writePrepareData(tool.data),
    ["confirmation"],
  );
}

/** Step 1's answer: the preview (the tool's own data schema), the expiry and the confirmation (an inert alphabet, passed whole: §13 lesson of PR #236). */
export const writePrepareData = (preview: z.ZodType) =>
  z.strictObject({
    preview,
    expiresAt: z.string(),
    confirmation: z
      .string()
      .max(4096)
      .regex(/^[A-Za-z0-9_-]+\.[0-9a-f]{64}$/),
  });

export const bookingCommitData = z.strictObject({
  id: z.uuid(),
  date: z.iso.date(),
  time: z.string(),
  party: z.number().int(),
  name: z.string(),
});

/** Registers every tool of the registry on a fresh server (stateless: one server per request, plan §3). */
export function registerConnectorTools(
  server: McpServer,
  clientFor: (token: string) => SupabaseClient,
  tools: readonly ConnectorTool[] = CONNECTOR_TOOLS,
): void {
  for (const tool of tools) {
    const annotations =
      tool.kind === "booking" || tool.kind === "write"
        ? {
            readOnlyHint: false,
            destructiveHint: true,
            idempotentHint: false,
            openWorldHint: false,
          }
        : {
            readOnlyHint: true,
            destructiveHint: false,
            idempotentHint: true,
            openWorldHint: false,
          };
    server.registerTool(
      tool.name,
      { title: tool.title, description: tool.description, inputSchema: tool.input, annotations },
      async (args: unknown, ctx: { http?: { authInfo?: { token: string } } }) => {
        const token = ctx.http?.authInfo?.token;
        if (token === undefined) return toolError("connector_not_granted");
        const supabase = clientFor(token);
        try {
          if (tool.kind === "booking") return await callBooking(supabase, args as BookingInput);
          if (tool.kind === "write")
            return await callWrite(supabase, tool, (args ?? {}) as Record<string, unknown>);
          return await callRpc(
            supabase,
            "connector_read",
            { p_tool: tool.name, p_args: args ?? {} },
            tool.name,
            tool.data,
          );
        } catch (thrown) {
          reportError(
            new Error(`connector: ${tool.name} threw (${(thrown as Error)?.name ?? "unknown"})`),
          );
          return toolError("internal");
        }
      },
    );
  }
}

/**
 * The /api/mcp handler (plan §3): stateless Streamable HTTP (mcp-handler 2, no session store), behind withMcpAuth with a required token. A missing,
 * foreign or expired token answers 401 with `WWW-Authenticate: Bearer resource_metadata="<APP_ORIGIN>/.well-known/oauth-protected-resource/api/mcp"`.
 * No telemetry spans and no event hook: tool arguments (guest names and phones for a booking) and the token are never logged.
 */
export function createConnectorMcpHandler(
  deps: McpDeps = DEFAULT_DEPS,
): (req: Request) => Promise<Response> {
  const mcp = createMcpHandler((server) => registerConnectorTools(server, deps.clientFor), {
    serverInfo: { name: "costi", version: "1.0.0" },
    instructions: SERVER_INSTRUCTIONS,
    telemetry: false,
    maxSubscriptions: 0,
    verboseLogs: false,
  });
  let origin: string | undefined;
  try {
    origin = readAppOrigin(deps.env);
  } catch (error) {
    reportError(error);
  }
  return withMcpAuth(mcp, (_req, token) => deps.verify(token), {
    required: true,
    resourceMetadataPath: RESOURCE_METADATA_PATH,
    ...(origin === undefined ? {} : { resourceUrl: origin }),
  });
}
