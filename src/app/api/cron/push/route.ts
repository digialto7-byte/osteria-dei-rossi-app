import { readPushEnv } from "@/lib/env";
import { runWebPushJob, type WebPushJobResult } from "@/server/cron/web-push-job";
import { withCron } from "@/server/cron/with-cron";
import { loadVapid } from "@/server/web-push/webpush";

// Next.js needs a literal here; tests/app/api/cron/push.test.ts pins it (PUSH_BATCH / PUSH_CONCURRENCY rounds of PUSH_TIMEOUT_MS fit inside it).
export const maxDuration = 60;

// pg_cron calls this every minute while a delivery is due (app.push_due), ADR-051. The work is awaited because pg_net waits for the answer. The keys are read and
// checked before the claim, so a missing or mismatched key claims nothing.
export const POST = withCron(
  { job: "web-push", countItems: (result: WebPushJobResult) => result.handled },
  (_request, admin) => {
    const env = readPushEnv();
    return runWebPushJob({ admin, vapid: loadVapid(env.privateKey, env.publicKey, env.subject) });
  },
);
