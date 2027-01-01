import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

// M24 step 7 (plan §5, "no new dependency"): the sorted names of dependencies and devDependencies are the ones of main 28a3848 (M0-M23).
// Adding a package, for instance a CSV or PDF library, fails here and needs a plan change.
// P2-7 S9 adds saxes 6.0.0 on purpose (plan docs/plans/2026-11-14-p2-7-xml-invoice-upload.md D-X12): the XML reader of the e-invoice import. It was
// already in the lockfile through jsdom; it is now a direct dependency.
// SP3 adds js-yaml 4.3.2 and @types/js-yaml 4.0.9 on purpose (lead decision, round 3 of PR #140): the workflow guard tests parse the YAML instead of searching its
// text. js-yaml was already in the lockfile through eslint; both are devDependencies, pinned exactly.
// js-yaml 4.3.2 -> 4.3.3 on purpose (2027-01-01): GHSA-2xrw-5p2q-h55j, high.
// The MCP connector PR 3b adds mcp-handler 2.4.0 and @modelcontextprotocol/server 2.4.0 on purpose (plan docs/plans/2026-11-29-mcp-connector.md §3, lead L4):
// the /api/mcp transport; and @modelcontextprotocol/client 2.4.0 as a devDependency, for the SDK-client smoke test. All three pinned exactly.
// Label printing PR 1 adds uqr 0.1.3 on purpose (plan docs/plans/2026-12-13-label-and-comanda-printing.md §1, ADR-052, lead OK 2026-12-13): the QR
// code of the food label, rendered as SVG in the browser. MIT, no dependencies of its own, pinned exactly.
const EXPECTED = [
  "@anthropic-ai/sdk",
  "@modelcontextprotocol/client",
  "@modelcontextprotocol/server",
  "@playwright/test",
  "@sentry/nextjs",
  "@supabase/ssr",
  "@supabase/supabase-js",
  "@tailwindcss/postcss",
  "@testing-library/dom",
  "@testing-library/react",
  "@types/js-yaml",
  "@types/node",
  "@types/react",
  "@types/react-dom",
  "@vitest/coverage-v8",
  "eslint",
  "eslint-config-next",
  "eslint-config-prettier",
  "fake-indexeddb",
  "js-yaml",
  "jsdom",
  "mcp-handler",
  "next",
  "prettier",
  "react",
  "react-dom",
  "saxes",
  "supabase",
  "tailwindcss",
  "tsx",
  "typescript",
  "uqr",
  "vitest",
  "zod",
];

describe("dependencies", () => {
  const pkg = JSON.parse(readFileSync(new URL("../../package.json", import.meta.url), "utf8")) as {
    dependencies: Record<string, string>;
    devDependencies: Record<string, string>;
  };

  it("are exactly the ones of main 28a3848 plus saxes (P2-7), js-yaml with its types (SP3), the MCP packages (MCP PR 3b) and uqr (label printing)", () => {
    expect([...Object.keys(pkg.dependencies), ...Object.keys(pkg.devDependencies)].sort()).toEqual(
      [...EXPECTED].sort(),
    );
  });

  it("the list is sorted and has no duplicate (self-test)", () => {
    expect(new Set(EXPECTED).size).toBe(EXPECTED.length);
  });
});

describe("js-yaml (SP3, a dev-only workflow parser)", () => {
  const pkg = JSON.parse(readFileSync(new URL("../../package.json", import.meta.url), "utf8")) as {
    dependencies: Record<string, string>;
    devDependencies: Record<string, string>;
  };

  it("is a devDependency pinned exactly, with its types, and not a runtime dependency", () => {
    expect(pkg.devDependencies["js-yaml"]).toBe("4.3.3");
    expect(pkg.devDependencies["@types/js-yaml"]).toBe("4.0.9");
    expect(pkg.dependencies["js-yaml"]).toBeUndefined();
  });
});

describe("saxes (P2-7 D-X12)", () => {
  const pkg = JSON.parse(readFileSync(new URL("../../package.json", import.meta.url), "utf8")) as {
    dependencies: Record<string, string>;
  };
  const lock = JSON.parse(
    readFileSync(new URL("../../package-lock.json", import.meta.url), "utf8"),
  ) as {
    packages: Record<string, { version: string; dev?: boolean }>;
  };

  it("is a runtime dependency at the exact locked version", () => {
    expect(pkg.dependencies["saxes"]).toBe("6.0.0");
    expect(lock.packages["node_modules/saxes"]?.version).toBe("6.0.0");
    expect(lock.packages["node_modules/saxes"]?.dev).toBeUndefined();
    expect(lock.packages["node_modules/xmlchars"]?.dev).toBeUndefined();
  });
});

describe("uqr (label printing PR 1, ADR-052)", () => {
  const pkg = JSON.parse(readFileSync(new URL("../../package.json", import.meta.url), "utf8")) as {
    dependencies: Record<string, string>;
  };
  const lock = JSON.parse(
    readFileSync(new URL("../../package-lock.json", import.meta.url), "utf8"),
  ) as {
    packages: Record<
      string,
      { version: string; dev?: boolean; dependencies?: Record<string, string> }
    >;
  };

  it("is a runtime dependency pinned exactly, with no dependency of its own", () => {
    expect(pkg.dependencies["uqr"]).toBe("0.1.3");
    expect(lock.packages["node_modules/uqr"]?.version).toBe("0.1.3");
    expect(lock.packages["node_modules/uqr"]?.dependencies).toBeUndefined();
  });
});
