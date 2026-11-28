import { describe, expect, it } from "vitest";
import { ConfigError, readAppOrigin, readConsoleHost } from "@/lib/env";

// SP3 step 16 (plan §3.5): CONSOLE_HOST is a host with an optional port; APP_ORIGIN is an origin with a scheme and nothing after it.
function rejected(read: () => unknown, name: string, value: string) {
  try {
    read();
    expect.unreachable();
  } catch (error) {
    expect(error).toBeInstanceOf(ConfigError);
    expect((error as ConfigError).variables).toEqual([name]);
    expect((error as ConfigError).message).not.toContain(value);
  }
}

describe("readConsoleHost", () => {
  it.each(["console.example.com", "console.example.com:8443", "127.0.0.1:3000", "localhost:3000"])(
    "accepts %s",
    (host) => {
      expect(readConsoleHost({ CONSOLE_HOST: host })).toBe(host);
    },
  );

  it("is undefined when unset or blank: no console anywhere (Q-P12)", () => {
    expect(readConsoleHost({})).toBeUndefined();
    expect(readConsoleHost({ CONSOLE_HOST: "" })).toBeUndefined();
  });

  it.each([
    "https://console.example.com",
    "console.example.com/",
    "console.example.com/locali",
    "Console.Example.com",
    " console.example.com",
    "console.example.com:",
    ":3000",
    "console.example.com:0",
    "console.example.com:65536",
    "console.example.com:80",
    "console.example.com:443",
    "127.0.0.1:03000",
    "127.0.0.1:00080",
    "console.example.com:3000:1",
    "a@console.example.com",
    "-console.example.com",
    "console..example.com",
    "console.example.com.",
  ])("rejects %j, naming the variable", (host) => {
    rejected(() => readConsoleHost({ CONSOLE_HOST: host }), "CONSOLE_HOST", host);
  });
});

describe("readAppOrigin", () => {
  it.each(["https://app.example.com", "http://localhost:3000", "https://app.example.com:8443"])(
    "accepts %s",
    (origin) => {
      expect(readAppOrigin({ APP_ORIGIN: origin })).toBe(origin);
    },
  );

  it("is undefined when unset or blank", () => {
    expect(readAppOrigin({})).toBeUndefined();
    expect(readAppOrigin({ APP_ORIGIN: "" })).toBeUndefined();
  });

  it.each([
    "app.example.com",
    "localhost:3000",
    "https://app.example.com/",
    "https://app.example.com/login",
    "https://app.example.com?a=1",
    "https://app.example.com#a",
    "https://user@app.example.com",
    "https://APP.example.com",
    "ftp://app.example.com",
    "javascript:alert(1)",
    " https://app.example.com",
  ])("rejects %j, naming the variable", (origin) => {
    rejected(() => readAppOrigin({ APP_ORIGIN: origin }), "APP_ORIGIN", origin);
  });
});

// Diagnostics (incident 2026-11-28): a rejected origin-style variable carries reason codes, never the value or a part of it.
const SECRET = "Zq9-hidden";
function reasonsOf(read: () => unknown, name: string): readonly string[] {
  try {
    read();
  } catch (error) {
    expect(error).toBeInstanceOf(ConfigError);
    const config = error as ConfigError;
    expect(config.variables).toEqual([name]);
    expect(config.message).toContain(name);
    return config.reasons[name] ?? [];
  }
  return expect.unreachable();
}

describe("APP_ORIGIN reason codes", () => {
  const origin = (value: string) =>
    reasonsOf(() => readAppOrigin({ APP_ORIGIN: value }), "APP_ORIGIN");

  it.each([
    [" https://app.example.com", "leading_or_trailing_whitespace"],
    ["https://app.example.com\n", "leading_or_trailing_whitespace"],
    ["https://app.example.com\t", "leading_or_trailing_whitespace"],
    ["https://App.example.com", "uppercase"],
    ["https://app.example.com/", "trailing_slash"],
    ["https://app.example.com/login", "has_path"],
    ["https://app.example.com?a=1", "has_path"],
    ["https://app.example.com#a", "has_path"],
    ["https://user@app.example.com", "has_credentials"],
    ["ftp://app.example.com", "not_http_scheme"],
    ["app.example.com", "not_http_scheme"],
    ["https://app.example.com\u200b", "invisible_character"],
    ["https://app.\u200bexample.com", "invisible_character"],
    ["https://app.example.com\u00a0", "leading_or_trailing_whitespace"],
    ["\ufeffhttps://app.example.com", "invisible_character"],
    ['"https://app.example.com"', "quotes_or_backticks"],
    ["'https://app.example.com'", "quotes_or_backticks"],
    ["`https://app.example.com`", "quotes_or_backticks"],
    ["https://app.example.com:443", "invalid_port"],
    ["http://app.example.com:80", "invalid_port"],
    ["https://app.example.com:0443", "invalid_port"],
    ["http://localhost:03000", "invalid_port"],
    ["https://app.example.com:", "invalid_port"],
    ["https://café.example.com", "host_not_canonical"],
    ["https://", "unparseable"],
    ["http://[", "unparseable"],
  ])("%j gives %s", (value, reason) => {
    expect(origin(value)).toContain(reason);
  });

  it("lists every reason that applies", () => {
    expect(origin(" HTTPS://App.example.com/ ")).toEqual(
      expect.arrayContaining(["leading_or_trailing_whitespace", "uppercase", "trailing_slash"]),
    );
  });

  it("never puts the value, or a part of it, in the error", () => {
    for (const value of [`https://${SECRET}.example.com/`, ` ${SECRET} `, `ftp://${SECRET}`]) {
      try {
        readAppOrigin({ APP_ORIGIN: value });
        expect.unreachable();
      } catch (error) {
        const config = error as ConfigError;
        const everything = JSON.stringify({
          message: config.message,
          reasons: config.reasons,
          variables: config.variables,
          stack: config.stack?.split("\n")[0],
        });
        expect(everything).not.toContain(SECRET);
        expect(everything).not.toContain("example.com");
      }
    }
  });

  it("uses unparseable only when the URL parser gives up", () => {
    expect(origin("https://app.example.com:443")).not.toContain("unparseable");
    expect(origin("https://café.example.com")).not.toContain("unparseable");
  });

  it("does not correct the value: a bad one still throws", () => {
    expect(() => readAppOrigin({ APP_ORIGIN: "https://app.example.com " })).toThrow(ConfigError);
  });
});

describe("CONSOLE_HOST reason codes", () => {
  const host = (value: string) =>
    reasonsOf(() => readConsoleHost({ CONSOLE_HOST: value }), "CONSOLE_HOST");

  it.each([
    [" console.example.com", "leading_or_trailing_whitespace"],
    ["console.example.com\n", "leading_or_trailing_whitespace"],
    ["Console.example.com", "uppercase"],
    ["https://console.example.com", "has_scheme"],
    ["console.example.com/", "trailing_slash"],
    ["console.example.com/locali", "has_path"],
    ["console.example.com\u200b", "invisible_character"],
    ['"console.example.com"', "quotes_or_backticks"],
    ["console.example.com:80", "invalid_port"],
    ["console.example.com:65536", "invalid_port"],
    ["console..example.com", "unparseable"],
  ])("%j gives %s", (value, reason) => {
    expect(host(value)).toContain(reason);
  });

  it("never puts the value in the error", () => {
    try {
      readConsoleHost({ CONSOLE_HOST: `https://${SECRET}.example.com/` });
      expect.unreachable();
    } catch (error) {
      const config = error as ConfigError;
      expect(JSON.stringify([config.message, config.reasons])).not.toContain(SECRET);
    }
  });
});

describe("ConfigError reasons", () => {
  it("is empty for a missing variable, and the message still names it", () => {
    const error = new ConfigError(["CRON_SECRET"]);
    expect(error.reasons).toEqual({});
    expect(error.message).toBe("Invalid or missing environment variables: CRON_SECRET");
  });

  it("appears in the message next to the variable name", () => {
    try {
      readAppOrigin({ APP_ORIGIN: "https://app.example.com/" });
      expect.unreachable();
    } catch (error) {
      expect((error as ConfigError).message).toBe(
        "Invalid or missing environment variables: APP_ORIGIN (trailing_slash)",
      );
    }
  });
});
