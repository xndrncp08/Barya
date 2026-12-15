import { test } from "node:test";
import assert from "node:assert/strict";
import { appSiteAssociation } from "./associations";

test("the app-site association lists only well-formed app IDs and only the email-link path", () => {
  assert.equal(appSiteAssociation(undefined), null);
  assert.equal(appSiteAssociation(" , bad, ABCDE.com.barya.ios, abcdefghij.com.barya.ios"), null);
  const association = appSiteAssociation("ZQB363653C.com.barya.ios, A1B2C3D4E5.com.example.barya.ios,evil,ZQB363653C.com.barya.ios");
  assert.deepEqual(association?.applinks.details[0].appIDs, ["ZQB363653C.com.barya.ios", "A1B2C3D4E5.com.example.barya.ios"]);
  assert.deepEqual(association?.applinks.details[0].components, [
    { "/": "/auth/confirm", "?": { token_hash: "?*", type: "signup" } },
    { "/": "/auth/confirm", "?": { token_hash: "?*", type: "recovery" } },
  ]);
  assert.deepEqual(association?.webcredentials.apps, ["ZQB363653C.com.barya.ios", "A1B2C3D4E5.com.example.barya.ios"]);
});
