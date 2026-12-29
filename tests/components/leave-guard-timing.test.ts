// @vitest-environment jsdom
import { createElement, startTransition, useState } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

vi.mock("next/navigation", () => ({ useRouter: () => ({ push: vi.fn() }) }));

const { LeaveGuardProvider, useLeaveGuard, useRequestLeave } =
  await import("@/components/nav/leave-guard");

// The guard must hold from the moment the page shows what it protects. Registered in a passive effect it came later than the paint, and a tap in that
// gap left the comanda with no question (on a loaded CI runner: order-page.test.ts, the wordmark). This render is outside act on purpose: act runs passive effects at once.
const env = globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean };
const before = env.IS_REACT_ACT_ENVIRONMENT;
beforeEach(() => {
  env.IS_REACT_ACT_ENVIRONMENT = false;
});
afterEach(() => {
  env.IS_REACT_ACT_ENVIRONMENT = before;
});

it("an exit tapped the instant the guarded content appears is already asked", async () => {
  const guard = vi.fn(() => true);
  const go = vi.fn();
  let show = () => undefined as void;
  function Page() {
    const [ready, setReady] = useState(false);
    show = () => startTransition(() => setReady(true));
    useLeaveGuard(ready ? guard : null);
    return ready ? createElement("p", { id: "ready" }) : null;
  }
  function Exit() {
    const leave = useRequestLeave();
    return createElement("button", { onClick: () => leave(go) });
  }
  const host = document.body.appendChild(document.createElement("div"));
  const root = createRoot(host);
  root.render(createElement(LeaveGuardProvider, null, createElement(Exit), createElement(Page)));
  await vi.waitFor(() => expect(host.querySelector("button")).not.toBeNull());
  const tapped = new Promise<void>((resolve) => {
    new MutationObserver((_, observer) => {
      if (!host.querySelector("#ready")) return;
      observer.disconnect();
      host.querySelector("button")!.click();
      resolve();
    }).observe(host, { childList: true, subtree: true });
  });
  show();
  await tapped;
  expect(guard).toHaveBeenCalledTimes(1);
  expect(go).not.toHaveBeenCalled();
  root.unmount();
  host.remove();
});
