import { describe, expect, it } from "vitest";
import { ApiError } from "@/lib/api/errors";
import { mapConnectorDbError } from "@/server/connector/errors";

const map = (code: string | undefined, message = "x") =>
  mapConnectorDbError({ code, message, details: null });

describe("mapConnectorDbError", () => {
  it.each([
    ["42501", 403, "forbidden"],
    ["22023", 400, "invalid_request"],
    ["P0002", 404, "not_found"],
  ])(
    "%s is a %i %s with a fixed Italian text, never the database message",
    (code, status, apiCode) => {
      const mapped = map(code, "secret detail") as ApiError;
      expect(mapped).toBeInstanceOf(ApiError);
      expect([mapped.status, mapped.code]).toEqual([status, apiCode]);
      expect(mapped.message).not.toContain("secret detail");
    },
  );

  it("anything else is a plain Error naming only the SQLSTATE", () => {
    const mapped = map("P0001", "connector_disabled");
    expect(mapped).not.toBeInstanceOf(ApiError);
    expect(mapped.message).toBe("Unexpected database error P0001");
    expect(map(undefined).message).toBe("Unexpected database error (no code)");
  });
});
