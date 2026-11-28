import { afterEach, describe, expect, it, vi } from "vitest";

const reportError = vi.fn();
vi.mock("@/lib/observability/report", () => ({ reportError }));

const { readConsoleLink } = await import("@/lib/platform/console-url");

afterEach(() => {
  vi.unstubAllEnvs();
  reportError.mockReset();
});

describe("readConsoleLink", () => {
  it("returns the console home when both variables are valid, and reports nothing", () => {
    vi.stubEnv("CONSOLE_HOST", "console.example.com");
    vi.stubEnv("APP_ORIGIN", "http://localhost:3000");
    expect(readConsoleLink()).toBe("http://console.example.com/");
    expect(reportError).not.toHaveBeenCalled();
  });

  it("is null with nothing set", () => {
    vi.stubEnv("CONSOLE_HOST", "");
    vi.stubEnv("APP_ORIGIN", "");
    expect(readConsoleLink()).toBeNull();
    expect(reportError).not.toHaveBeenCalled();
  });

  it("returns null and reports one ConfigError with the codes, not the value, for a bad APP_ORIGIN", () => {
    vi.stubEnv("CONSOLE_HOST", "console.example.com");
    vi.stubEnv("APP_ORIGIN", "https://Hidden-Venue.example.com/");
    const logged = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(readConsoleLink()).toBeNull();
    expect(reportError).toHaveBeenCalledTimes(1);
    const error = reportError.mock.calls[0]![0] as Error;
    expect(error.message).toContain("APP_ORIGIN (uppercase, trailing_slash)");
    expect(error.message).not.toContain("Hidden-Venue");
    expect(logged.mock.calls.flat().join(" ")).not.toContain("Hidden-Venue");
    logged.mockRestore();
  });

  it("names both variables when both are bad", () => {
    vi.stubEnv("CONSOLE_HOST", "console.example.com/");
    vi.stubEnv("APP_ORIGIN", "app.example.com");
    const logged = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(readConsoleLink()).toBeNull();
    const message = (reportError.mock.calls[0]![0] as Error).message;
    expect(message).toContain("CONSOLE_HOST (trailing_slash)");
    expect(message).toContain("APP_ORIGIN (not_http_scheme)");
    logged.mockRestore();
  });
});
