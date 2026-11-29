import { readdirSync, readFileSync } from "node:fs";
import { dirname, join, normalize, relative } from "node:path";
import { describe, expect, it } from "vitest";

// MCP plan §3 and §7 (AT11), CLAUDE.md rule 2: the Bearer client (the caller's own connector token, publishable key) is used only by the MCP tools;
// the consent client (cookie session plus the app's Origin) only by the consent service; and nothing on the connector path (src/server/connector/**,
// src/app/api/mcp/**, the metadata routes, the consent page and routes) imports the secret-key module or reads SUPABASE_SECRET_KEY.
const SPECIFIER =
  /(?:\bfrom\s*|\bimport\s*\(\s*|\bimport\s+|\brequire\s*\(\s*|\bvi\.mock\s*\(\s*)["']([^"']+)["']/g;

function targets(source: string, file: string): string[] {
  return [...source.matchAll(SPECIFIER)].flatMap((match) => {
    let target = match[1] ?? "";
    if (target.startsWith("@/")) target = `src/${target.slice(2)}`;
    else if (target.startsWith(".")) target = normalize(join(dirname(file), target));
    else return [];
    return [target.replace(/\.[cm]?[jt]sx?$/, "")];
  });
}

function sourceFiles(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) return sourceFiles(path);
    return /\.(ts|tsx|js|jsx|mjs)$/.test(entry.name) ? [path] : [];
  });
}

const ROOT = process.cwd();
const files = sourceFiles(join(ROOT, "src")).map((path) => ({
  file: relative(ROOT, path),
  source: readFileSync(path, "utf8"),
}));
const importersOf = (module: string) =>
  files
    .filter(
      (f) =>
        f.file.replace(/\.[cm]?[jt]sx?$/, "") !== module &&
        targets(f.source, f.file).includes(module),
    )
    .map((f) => f.file);

const CONNECTOR_PATH = [
  "src/server/connector/",
  "src/app/api/mcp/",
  "src/app/.well-known/",
  "src/app/api/connector/",
  "src/app/(public)/oauth/",
  "src/lib/supabase/bearer.ts",
  "src/lib/supabase/consent.ts",
];

describe("the connector's Supabase clients", () => {
  it("the Bearer client is imported only by the MCP handler", () => {
    expect(importersOf("src/lib/supabase/bearer")).toEqual(["src/server/connector/mcp.ts"]);
  });

  it("the consent client is imported only by the consent service", () => {
    expect(importersOf("src/lib/supabase/consent")).toEqual(["src/server/connector/consent.ts"]);
  });

  it("nothing on the connector path imports the admin (secret-key) client or the privileged module, or reads SUPABASE_SECRET_KEY (AT11)", () => {
    const onPath = files.filter((f) => CONNECTOR_PATH.some((p) => f.file.startsWith(p)));
    expect(onPath.length).toBeGreaterThan(10);
    for (const f of onPath) {
      expect([
        f.file,
        targets(f.source, f.file).filter((t) => /supabase\/admin|staff-auth\/privileged/.test(t)),
      ]).toEqual([f.file, []]);
      expect([f.file, /SUPABASE_SECRET_KEY|SERVICE_ROLE/.test(f.source)]).toEqual([f.file, false]);
    }
  });

  it("the Bearer client uses the publishable key and the caller's token only", () => {
    const source = readFileSync(join(ROOT, "src/lib/supabase/bearer.ts"), "utf8");
    expect(source).toMatch(/supabasePublishableKey/);
    expect(source).toMatch(/Authorization: `Bearer \$\{token\}`/);
    expect(source).toMatch(/persistSession: false, autoRefreshToken: false/);
  });

  it("/api/mcp is not behind withApi (which refuses connector tokens) and runs on Node", () => {
    const route = readFileSync(join(ROOT, "src/app/api/mcp/route.ts"), "utf8");
    expect(route).not.toMatch(/lib\/api\/with-api/);
    expect(route).toMatch(/export const runtime = "nodejs"/);
    expect(route).toMatch(/export const maxDuration = 60/);
  });

  it("the MCP handler writes no telemetry span and registers no event hook (tool arguments can hold a guest's name and phone)", () => {
    const source = readFileSync(join(ROOT, "src/server/connector/mcp.ts"), "utf8");
    expect(source).toMatch(/telemetry: false/);
    expect(source).not.toMatch(/onEvent|verboseLogs: true|console\./);
  });
});
