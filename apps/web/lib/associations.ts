/**
 * The Apple app-site association for this origin. Email links (`/auth/confirm` with a token hash) open the iOS app
 * when it is installed, and the app shares this site's saved passwords. `ids` is BARYA_IOS_APP_IDS: comma-separated
 * "<team ID>.<bundle ID>" values. Malformed entries are ignored; with none left there is no association.
 */
export function appSiteAssociation(ids: string | undefined) {
  const appIDs = [...new Set((ids ?? "").split(",").map((id) => id.trim()).filter((id) => /^[A-Z0-9]{10}\.[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/.test(id)))];
  if (appIDs.length === 0) return null;
  return {
    applinks: {
      details: [{
        appIDs,
        components: ["signup", "recovery"].map((type) => ({ "/": "/auth/confirm", "?": { token_hash: "?*", type } })),
      }],
    },
    webcredentials: { apps: appIDs },
  };
}
