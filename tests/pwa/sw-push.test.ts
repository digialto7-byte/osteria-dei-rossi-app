import { describe, expect, it, vi } from "vitest";
import { ORIGIN, loadWorker } from "./sw-harness";

// Web push (ADR-051): the worker's push and notificationclick handlers. Fake data only.
describe("public/sw.js push", () => {
  it("shows a new request with the venue as the body and the day's link", async () => {
    const worker = loadWorker("t1");
    await worker.push({
      v: 1,
      type: "reservation.request",
      venue: "Osteria Demo",
      url: "/prenotazioni?data=2026-12-10",
    });
    expect(worker.showNotification).toHaveBeenCalledWith("Nuova richiesta di prenotazione", {
      body: "Osteria Demo",
      tag: "reservation.request|/prenotazioni?data=2026-12-10",
      renotify: true,
      data: { url: "/prenotazioni?data=2026-12-10" },
    });
  });

  it.each([
    ["reservation.cancelled", "Prenotazione annullata dal cliente"],
    ["reservation.request_cancelled", "Richiesta annullata dal cliente"],
  ])(
    "shows a guest's cancellation (%s) with its own title and the day's link",
    async (type, title) => {
      const worker = loadWorker("t1");
      const url = "/prenotazioni?data=2026-12-10";
      await worker.push({ v: 1, type, venue: "Osteria Demo", url });
      expect(worker.showNotification).toHaveBeenCalledWith(title, {
        body: "Osteria Demo",
        tag: `${type}|${url}`,
        renotify: true,
        data: { url },
      });
    },
  );

  it("still shows a notification for a payload it cannot read, and never keeps a foreign link", async () => {
    const worker = loadWorker("t1");
    await worker.push("not json");
    await worker.push({
      v: 1,
      type: "reservation.new",
      venue: "Osteria Demo",
      url: "https://evil.example/x",
    });
    await worker.push({
      v: 1,
      type: "reservation.new",
      venue: "Osteria Demo",
      url: "//evil.example/x",
    });
    const calls = worker.showNotification.mock.calls as unknown as [
      string,
      { data: { url: string } },
    ][];
    expect(calls.map((c) => c[0])).toEqual(["Costì", "Nuova prenotazione", "Nuova prenotazione"]);
    expect(calls.map((c) => c[1].data.url)).toEqual([
      "/prenotazioni",
      "/prenotazioni",
      "/prenotazioni",
    ]);
  });

  it("a tap focuses an open window of the app and moves it to the link", async () => {
    const worker = loadWorker("t1");
    const win = { url: `${ORIGIN}/tavoli`, focus: vi.fn(), navigate: vi.fn() };
    win.focus.mockResolvedValue(win);
    win.navigate.mockResolvedValue(win);
    worker.windows.push(win);
    const close = await worker.click({ url: "/prenotazioni?data=2026-12-10" });
    expect(close).toHaveBeenCalled();
    expect(win.navigate).toHaveBeenCalledWith(`${ORIGIN}/prenotazioni?data=2026-12-10`);
    expect(worker.openWindow).not.toHaveBeenCalled();
  });

  it("with no window open, a tap opens one on the link (a foreign link falls back to Prenotazioni)", async () => {
    const worker = loadWorker("t1");
    await worker.click({ url: "/prenotazioni?data=2026-12-10" });
    await worker.click({ url: "https://evil.example/x" });
    expect(worker.openWindow.mock.calls).toEqual([
      [`${ORIGIN}/prenotazioni?data=2026-12-10`],
      [`${ORIGIN}/prenotazioni`],
    ]);
  });

  it("opens a new window when the open one cannot be navigated (not controlled by this worker)", async () => {
    const worker = loadWorker("t1");
    const win = { url: `${ORIGIN}/tavoli`, focus: vi.fn(), navigate: vi.fn() };
    win.focus.mockResolvedValue(win);
    win.navigate.mockRejectedValue(new TypeError("not controlled"));
    worker.windows.push(win);
    await worker.click({ url: "/prenotazioni?data=2026-12-10" });
    expect(worker.openWindow).toHaveBeenCalledWith(`${ORIGIN}/prenotazioni?data=2026-12-10`);
  });
});
