import type { BadgeTone } from "@/components/ui";
import type { MessageKey } from "@/lib/i18n";
import type { ConnectorGrant } from "@/server/connector/output";

/** The label and badge tone of a grant's status. */
export function grantStatus(status: ConnectorGrant["status"]): {
  key: MessageKey;
  tone: BadgeTone;
} {
  switch (status) {
    case "active":
      return { key: "connector.grants.status.active", tone: "success" };
    case "expired":
      return { key: "connector.grants.status.expired", tone: "neutral" };
    case "revoked":
      return { key: "connector.grants.status.revoked", tone: "neutral" };
  }
}

/** Active grants first, then the rest; newest first inside each group (the server's order). */
export function sortGrants(grants: readonly ConnectorGrant[]): ConnectorGrant[] {
  return [
    ...grants.filter((g) => g.status === "active"),
    ...grants.filter((g) => g.status !== "active"),
  ];
}
