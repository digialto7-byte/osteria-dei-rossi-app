import { Card, Heading } from "@/components/ui";
import { t } from "@/lib/i18n";
import { ConsentScreen } from "./consent-screen";

/**
 * The OAuth consent page of the Claude connector (MCP plan §2.2), the "authorization path" configured in Supabase. Signed out, the proxy sends the
 * visitor to /login with `next`, so the normal sign-in (password, then the code: aal2) brings them back here. Every value comes from /api/connector/*.
 */
export default async function ConsentPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const params = await searchParams;
  const authorizationId =
    typeof params.authorization_id === "string" ? params.authorization_id : "";
  return (
    <Card className="mt-4 flex flex-col gap-5 px-5 pt-7 pb-6">
      <Heading>{t("connector.consent.title")}</Heading>
      <ConsentScreen authorizationId={authorizationId} />
    </Card>
  );
}
