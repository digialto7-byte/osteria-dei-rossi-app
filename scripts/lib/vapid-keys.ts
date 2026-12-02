import { createECDH } from "node:crypto";
import { writeFileSync } from "node:fs";

/**
 * Makes a VAPID key pair for web push (ADR-051). The private key goes only into the file (created new, mode 0600, never overwritten); the caller prints only
 * the public key. The private key is 32 bytes and the public key the 65-byte uncompressed point, both base64url without padding (as src/lib/env reads them).
 */
export function generateVapidKeys(privateKeyPath: string): { publicKey: string } {
  const ecdh = createECDH("prime256v1");
  ecdh.generateKeys();
  const d = ecdh.getPrivateKey();
  const privateKey = Buffer.concat([Buffer.alloc(32 - d.length), d]).toString("base64url");
  // flag "wx": fails if the file exists, so an earlier key is never lost or replaced by mistake.
  writeFileSync(privateKeyPath, privateKey, { mode: 0o600, flag: "wx" });
  return { publicKey: ecdh.getPublicKey().toString("base64url") };
}
