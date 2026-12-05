// @vitest-environment jsdom
import { createElement } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { InfoTip } from "@/components/info-tip";

afterEach(cleanup);

const setup = () => render(createElement(InfoTip, null, "Testo di aiuto"));

describe("InfoTip", () => {
  it("is closed by default", () => {
    setup();
    const button = screen.getByRole("button", { name: "Informazioni" });
    expect(button.getAttribute("aria-expanded")).toBe("false");
    expect(screen.getByText("Testo di aiuto").hidden).toBe(true);
  });

  it("toggles on click and links the button to the text", () => {
    setup();
    const button = screen.getByRole("button", { name: "Informazioni" });
    fireEvent.click(button);
    expect(button.getAttribute("aria-expanded")).toBe("true");
    const text = screen.getByText("Testo di aiuto");
    expect(text.hidden).toBe(false);
    expect(text.id).toBe(button.getAttribute("aria-controls"));
    fireEvent.click(button);
    expect(button.getAttribute("aria-expanded")).toBe("false");
    expect(screen.getByText("Testo di aiuto").hidden).toBe(true);
  });

  it("closes on Escape", () => {
    setup();
    const button = screen.getByRole("button", { name: "Informazioni" });
    fireEvent.click(button);
    fireEvent.keyDown(document, { key: "Escape" });
    expect(button.getAttribute("aria-expanded")).toBe("false");
  });

  it("accepts a custom accessible name", () => {
    render(createElement(InfoTip, { label: "Perché?" }, "x"));
    expect(screen.getByRole("button", { name: "Perché?" })).toBeTruthy();
  });
});
