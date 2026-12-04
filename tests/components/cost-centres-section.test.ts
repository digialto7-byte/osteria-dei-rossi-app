// @vitest-environment jsdom
import { createElement } from "react";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

type Result = { ok: true; data: unknown } | { ok: false; error: { message: string } };
const apiJson =
  vi.fn<(path: string, init?: { method?: string; body?: unknown }) => Promise<Result>>();
let role: string | null = "owner";
vi.mock("@/lib/api/client", () => ({
  apiJson: (...args: Parameters<typeof apiJson>) => apiJson(...args),
}));
vi.mock("@/components/use-me", () => ({
  useMe: () => ({ me: role ? { user: { role } } : null, retry: () => {} }),
}));

// Founder 2026-12-03: «Centri di costo» moved inside the Costi fissi page as a section.
const { CostCentresSection: CostCentresPage } =
  await import("@/app/(owner)/costi/impostazioni/cost-centres-section");

const PULIZIE = {
  id: "cc000000-0000-4000-8000-000000000001",
  name: "Pulizie (demo)",
  isActive: true,
  countsAsFixed: true,
};
const GAS = {
  id: "cc000000-0000-4000-8000-000000000002",
  name: "Gas (demo)",
  isActive: false,
  countsAsFixed: false,
};

function serve(list: unknown[], write: Result = { ok: true, data: {} }) {
  apiJson.mockImplementation(async (_path, init) =>
    init?.method ? write : { ok: true, data: { costCentres: list } },
  );
}

beforeEach(() => {
  role = "owner";
  apiJson.mockReset();
});
afterEach(cleanup);

describe("Centri di costo section (inside Costi fissi)", () => {
  it("lists the centres, asks for inactive ones too on demand, and marks them", async () => {
    serve([PULIZIE]);
    render(createElement(CostCentresPage));
    expect(await screen.findByText("Pulizie (demo)")).toBeTruthy();
    expect(apiJson).toHaveBeenCalledWith("/api/cost-centres?active=true");
    serve([PULIZIE, GAS]);
    fireEvent.click(screen.getByLabelText("Mostra anche i disattivati"));
    expect(await screen.findByText("Gas (demo)")).toBeTruthy();
    expect(apiJson).toHaveBeenCalledWith("/api/cost-centres?active=all");
    expect(screen.getByText(/disattivato/)).toBeTruthy();
    expect(screen.getByRole("button", { name: "Riattiva" })).toBeTruthy();
  });

  it("adds a centre with POST", async () => {
    serve([]);
    render(createElement(CostCentresPage));
    await screen.findByText("Nessun elemento.");
    // With no centre yet, the add form is already open (useCollapsibleAdd).
    fireEvent.change(screen.getByLabelText("Nome"), { target: { value: "Pulizie (demo)" } });
    await act(async () => {
      fireEvent.submit(screen.getByRole("form", { name: "Nuovo centro di costo" }));
    });
    expect(apiJson).toHaveBeenCalledWith("/api/cost-centres", {
      method: "POST",
      body: { name: "Pulizie (demo)" },
    });
    expect(await screen.findByText("Centro di costo aggiunto.")).toBeTruthy();
  });

  it("renames with PATCH and shows the server's message on a duplicate", async () => {
    serve([PULIZIE], {
      ok: false,
      error: { message: "Esiste già un centro di costo con questo nome." },
    });
    render(createElement(CostCentresPage));
    await screen.findByText("Pulizie (demo)");
    fireEvent.click(screen.getByRole("button", { name: "Rinomina Pulizie (demo)" }));
    const input = screen.getByLabelText("Nuovo nome per Pulizie (demo)") as HTMLInputElement;
    expect(input.value).toBe("Pulizie (demo)");
    expect(input.maxLength).toBe(60);
    fireEvent.change(input, { target: { value: "Gas (demo)" } });
    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Salva" }));
    });
    expect(apiJson).toHaveBeenCalledWith(`/api/cost-centres/${PULIZIE.id}`, {
      method: "PATCH",
      body: { name: "Gas (demo)" },
    });
    await waitFor(() =>
      expect(screen.getByRole("alert").textContent).toContain(
        "Esiste già un centro di costo con questo nome.",
      ),
    );
  });

  it("deactivates with PATCH isActive false after the confirmation", async () => {
    serve([PULIZIE]);
    render(createElement(CostCentresPage));
    await screen.findByText("Pulizie (demo)");
    fireEvent.click(screen.getByRole("button", { name: "Disattiva" }));
    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Conferma" }));
    });
    expect(apiJson).toHaveBeenCalledWith(`/api/cost-centres/${PULIZIE.id}`, {
      method: "PATCH",
      body: { isActive: false },
    });
  });

  it("toggles «Conta nei costi fissi» with PATCH countsAsFixed", async () => {
    serve([PULIZIE]);
    render(createElement(CostCentresPage));
    await screen.findByText("Pulizie (demo)");
    const toggle = screen.getByRole("checkbox", {
      name: "Conta nei costi fissi: Pulizie (demo)",
    }) as HTMLInputElement;
    expect(toggle.checked).toBe(true);
    await act(async () => {
      fireEvent.click(toggle);
    });
    expect(apiJson).toHaveBeenCalledWith(`/api/cost-centres/${PULIZIE.id}`, {
      method: "PATCH",
      body: { countsAsFixed: false },
    });
  });

  it("hides the toggle and the edit buttons from a role that cannot edit", async () => {
    role = "chef";
    serve([PULIZIE]);
    render(createElement(CostCentresPage));
    await screen.findByText("Pulizie (demo)");
    expect(screen.queryByRole("checkbox", { name: /Conta nei costi fissi/ })).toBeNull();
    expect(screen.queryByRole("button", { name: "Rinomina Pulizie (demo)" })).toBeNull();
  });

  it("offers no delete", async () => {
    serve([PULIZIE]);
    render(createElement(CostCentresPage));
    await screen.findByText("Pulizie (demo)");
    expect(screen.queryByRole("button", { name: /elimina/i })).toBeNull();
  });
});
