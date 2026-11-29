// Who sees «Collegamento a Claude» (/impostazioni/claude, MCP plan §6): the owner and the admin, the same roles as app.connector_roles(). Hiding a
// link is not authorisation: the API and Postgres enforce the same roles.
export const canManageConnector = (role: string): boolean => role === "owner" || role === "admin";
