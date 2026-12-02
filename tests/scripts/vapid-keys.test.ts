import { createECDH } from "node:crypto";
import { mkdtempSync, readFileSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { generateVapidKeys } from "../../scripts/lib/vapid-keys";

describe("scripts/vapid-keys (ADR-051 founder step)", () => {
  it("writes a 32-byte private key to a new 0600 file and returns only the matching public key", () => {
    const path = join(mkdtempSync(join(tmpdir(), "vapid-")), ".vapid-private");
    const { publicKey } = generateVapidKeys(path);
    const privateKey = readFileSync(path, "utf8");
    expect(privateKey).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(publicKey).toMatch(/^B[A-Za-z0-9_-]{86}$/);
    expect(statSync(path).mode & 0o777).toBe(0o600);
    const ecdh = createECDH("prime256v1");
    ecdh.setPrivateKey(Buffer.from(privateKey, "base64url"));
    expect(ecdh.getPublicKey().toString("base64url")).toBe(publicKey);
  });

  it("never overwrites an existing key file", () => {
    const path = join(mkdtempSync(join(tmpdir(), "vapid-")), ".vapid-private");
    generateVapidKeys(path);
    const first = readFileSync(path, "utf8");
    expect(() => generateVapidKeys(path)).toThrow(/EEXIST/);
    expect(readFileSync(path, "utf8")).toBe(first);
  });

  it("the CLI prints the public key only, and .vapid-private is ignored by git", () => {
    const cli = readFileSync(new URL("../../scripts/vapid-keys.ts", import.meta.url), "utf8");
    expect(cli.match(/console\.(log|error)\(/g)).toHaveLength(3);
    expect(cli).not.toMatch(/console\.\w+\([^)]*privateKey/);
    expect(readFileSync(new URL("../../.gitignore", import.meta.url), "utf8")).toMatch(
      /^\/\.vapid-private$/m,
    );
  });
});
