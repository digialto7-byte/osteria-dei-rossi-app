// Makes the VAPID key pair for web push (ADR-051, founder step). Run on your own computer, in the repository folder:
//   npx tsx scripts/vapid-keys.ts
// It prints ONLY the public key. The private key is written to ./.vapid-private (mode 600, ignored by git) and is never printed: put it into Vercel
// (VAPID_PRIVATE_KEY, Production, Sensitive) from that file, then delete the file. Never paste it into a chat, an issue or a commit.
import { generateVapidKeys } from "./lib/vapid-keys";

const PATH = ".vapid-private";
try {
  const { publicKey } = generateVapidKeys(PATH);
  console.log(`NEXT_PUBLIC_VAPID_PUBLIC_KEY=${publicKey}`);
  console.log(
    `The private key is in ${PATH} (only you can read it). Put it into Vercel as VAPID_PRIVATE_KEY, then delete the file.`,
  );
} catch (error) {
  const code =
    typeof error === "object" && error !== null && "code" in error ? String(error.code) : "unknown";
  console.error(
    code === "EEXIST"
      ? `${PATH} already exists: use it or delete it first.`
      : `Could not write ${PATH} (${code}).`,
  );
  process.exit(1);
}
