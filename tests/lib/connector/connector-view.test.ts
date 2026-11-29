import { describe, expect, it } from "vitest";
import { canManageConnector } from "@/lib/connector/connector-access";
import { grantStatus, sortGrants } from "@/lib/connector/connector-view";
import { readConnectorClientId } from "@/lib/env";
import { ConfigError } from "@/lib/env";
import type { ConnectorGrant } from "@/server/connector/output";

const grant = (id: string, status: ConnectorGrant["status"]): ConnectorGrant => ({
  id,
  userName: "Titolare Demo",
  clientName: "Claude",
  mine: false,
  grantedAt: "2026-11-29T10:00:00+00:00",
  expiresAt: "2026-12-29T10:00:00+00:00",
  revokedAt: status === "revoked" ? "2026-11-30T10:00:00+00:00" : null,
  status,
});

describe("connector view", () => {
  it("only the owner and the admin see the section", () => {
    expect(["owner", "admin", "chef", "waiter"].filter(canManageConnector)).toEqual([
      "owner",
      "admin",
    ]);
  });

  it("labels each status, active in the success tone", () => {
    expect(grantStatus("active")).toEqual({
      key: "connector.grants.status.active",
      tone: "success",
    });
    expect(grantStatus("expired")).toEqual({
      key: "connector.grants.status.expired",
      tone: "neutral",
    });
    expect(grantStatus("revoked")).toEqual({
      key: "connector.grants.status.revoked",
      tone: "neutral",
    });
  });

  it("lists active grants first and keeps the server's order inside each group", () => {
    const list = [
      grant("1", "revoked"),
      grant("2", "active"),
      grant("3", "expired"),
      grant("4", "active"),
    ];
    expect(sortGrants(list).map((g) => g.id)).toEqual(["2", "4", "1", "3"]);
  });
});

describe("readConnectorClientId", () => {
  it("reads a client id, and treats unset or blank as none", () => {
    expect(
      readConnectorClientId({ CONNECTOR_OAUTH_CLIENT_ID: "0a000000-0000-4000-8000-0000000000c1" }),
    ).toBe("0a000000-0000-4000-8000-0000000000c1");
    expect(readConnectorClientId({})).toBeUndefined();
    expect(readConnectorClientId({ CONNECTOR_OAUTH_CLIENT_ID: "" })).toBeUndefined();
  });

  it("refuses a value that is not an id, naming only the variable", () => {
    const read = () => readConnectorClientId({ CONNECTOR_OAUTH_CLIENT_ID: "a b<script>" });
    expect(read).toThrow(ConfigError);
    expect(read).toThrow(/CONNECTOR_OAUTH_CLIENT_ID/);
    expect(read).not.toThrow(/script/);
  });
});
