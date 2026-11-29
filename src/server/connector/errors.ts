import { ApiError } from "@/lib/api/errors";
import { t } from "@/lib/i18n";
import type { DbError } from "@/server/master/db-errors";

/**
 * Turns a database error of the connector procedures (MCP plan §6) into an ApiError with a fixed Italian message. The database message is never
 * sent; anything unexpected is a plain Error that names only the SQLSTATE, for the 500 handler.
 */
export function mapConnectorDbError(error: DbError): ApiError | Error {
  switch (error.code) {
    case "42501":
      return new ApiError(403, "forbidden", t("connector.error.forbidden"));
    case "22023":
      return new ApiError(400, "invalid_request", t("connector.error.invalid"));
    case "P0002":
      return new ApiError(404, "not_found", t("connector.error.notFound"));
  }
  return new Error(`Unexpected database error ${error.code ?? "(no code)"}`);
}
