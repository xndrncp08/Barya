import { appSiteAssociation } from "@/lib/associations";

export const dynamic = "force-dynamic";

// iOS fetches this without redirects and requires JSON; it is absent until BARYA_IOS_APP_IDS is set.
export function GET() {
  const association = appSiteAssociation(process.env.BARYA_IOS_APP_IDS);
  if (!association) return new Response("Not found", { status: 404 });
  return Response.json(association, { headers: { "Cache-Control": "public, max-age=3600" } });
}
