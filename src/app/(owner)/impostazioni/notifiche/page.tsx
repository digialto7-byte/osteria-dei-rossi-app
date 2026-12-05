"use client";

import { useEffect, useState } from "react";
import { Button, Card, ErrorAlert, Heading, Muted, SuccessNote } from "@/components/ui";
import { apiJson } from "@/lib/api/client";
import { t } from "@/lib/i18n";
import {
  keyBytes,
  pushSupport,
  readPushEnv,
  subscriptionBody,
  type PushSupport,
} from "@/lib/web-push/client";
import { InfoTip } from "@/components/info-tip";

type State = { support: PushSupport | "loading"; subscribed: boolean };

/** What this browser can do and whether it is subscribed; a browser already subscribed is saved again (idempotent), so the server agrees. */
async function readState(): Promise<State> {
  const support = pushSupport(readPushEnv());
  if (support !== "ready") return { support, subscribed: false };
  const registration = await workerRegistration();
  if (!registration) return { support: "unsupported", subscribed: false };
  const subscription = await registration.pushManager.getSubscription();
  if (!subscription) return { support, subscribed: false };
  // A browser the server will not keep for this person (another person's, a role without notifications) is shown as off.
  const saved = await apiJson("/api/push/subscription", {
    method: "POST",
    body: subscriptionBody(subscription),
  });
  return { support, subscribed: saved.ok };
}

/** The app's worker, or null when none is registered (production only); never waits for one forever. */
async function workerRegistration(): Promise<ServiceWorkerRegistration | null> {
  return (await navigator.serviceWorker.getRegistration()) ?? null;
}

async function currentSubscription(): Promise<PushSubscription | null> {
  const registration = await workerRegistration();
  return registration ? registration.pushManager.getSubscription() : null;
}

/**
 * Impostazioni › «Notifiche» (ADR-051): new-reservation pushes on this device, for owner and admin. Turning them on asks for the permission
 * (from the tap), subscribes the browser and saves it through POST /api/push/subscription; on load a browser that is already subscribed is saved
 * again (idempotent), so the server and the browser agree.
 */
export default function NotificationsPage() {
  const [state, setState] = useState<State>({ support: "loading", subscribed: false });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [note, setNote] = useState<string | null>(null);

  useEffect(() => {
    void readState().then(setState);
  }, []);

  async function run(action: () => Promise<string | null>) {
    setBusy(true);
    setError(null);
    setNote(null);
    try {
      setNote(await action());
    } catch {
      setError(t("webPush.error.generic"));
    }
    setState(await readState());
    setBusy(false);
  }

  const enable = () =>
    run(async () => {
      if ((await Notification.requestPermission()) !== "granted") return null;
      const registration = await workerRegistration();
      if (!registration) throw new Error("no_worker");
      const subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: keyBytes(readPushEnv().publicKey ?? ""),
      });
      const saved = await apiJson("/api/push/subscription", {
        method: "POST",
        body: subscriptionBody(subscription),
      });
      if (!saved.ok) {
        await subscription.unsubscribe();
        setError(saved.error.message);
      }
      return null;
    });

  const disable = () =>
    run(async () => {
      const subscription = await currentSubscription();
      if (subscription) {
        await apiJson("/api/push/subscription", {
          method: "DELETE",
          body: { endpoint: subscription.endpoint },
        });
        await subscription.unsubscribe();
      }
      return null;
    });

  const test = () =>
    run(async () => {
      const sent = await apiJson("/api/push/test", { method: "POST", body: {} });
      if (!sent.ok) {
        setError(sent.error.message);
        return null;
      }
      return t("webPush.testSent");
    });

  const { support, subscribed } = state;
  return (
    <>
      <Heading>{t("webPush.title")}</Heading>
      <Card>
        <InfoTip>{t("webPush.intro")}</InfoTip>
        <div
          className="mt-3 flex flex-wrap gap-2"
          data-testid="web-push-card"
          data-support={support}
        >
          {support === "loading" && <Muted>{t("common.loading")}</Muted>}
          {support === "not_configured" && <Muted>{t("webPush.notConfigured")}</Muted>}
          {support === "ios_install" && <Muted>{t("webPush.iosInstall")}</Muted>}
          {support === "unsupported" && <Muted>{t("webPush.unsupported")}</Muted>}
          {support === "denied" && <Muted>{t("webPush.denied")}</Muted>}
          {support === "ready" && !subscribed && (
            <Button onClick={() => void enable()} disabled={busy}>
              {t("webPush.enable")}
            </Button>
          )}
          {support === "ready" && subscribed && (
            <>
              <Muted>{t("webPush.on")}</Muted>
              <Button variant="secondary" onClick={() => void test()} disabled={busy}>
                {t("webPush.test")}
              </Button>
              <Button variant="secondary" onClick={() => void disable()} disabled={busy}>
                {t("webPush.disable")}
              </Button>
            </>
          )}
        </div>
        {note && <SuccessNote role="status">{note}</SuccessNote>}
        <ErrorAlert message={error} />
      </Card>
    </>
  );
}
