import { expect, test } from "@playwright/test";
import { axe, openSample } from "./support";

// A design review tour: every workspace view at desktop and phone widths, light and dark, with axe.
// Run with BARYA_TOUR=<output directory>; ordinary runs skip it.
const output = process.env.BARYA_TOUR;
test.skip(!output, "Set BARYA_TOUR to a directory to capture the design tour.");

const views = ["overview", "inbox", "wallet", "autopilot", "work", "paycheques", "future", "chronos", "multiverse", "decisions"];

test("design tour", async ({ page }) => {
  test.setTimeout(240_000);
  await page.goto("/workspace");
  for (const scheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.screenshot({ path: `${output}/web-signin-${scheme}-desktop.png`, animations: "disabled" });
    await page.setViewportSize({ width: 390, height: 844 });
    await page.screenshot({ path: `${output}/web-signin-${scheme}-mobile.png`, fullPage: true, animations: "disabled" });
  }
  await page.emulateMedia({ colorScheme: "light" });
  await page.setViewportSize({ width: 1440, height: 900 });
  await openSample(page);
  for (const view of views) {
    await page.goto(`/workspace#${view}`);
    await page.waitForLoadState("networkidle");
    await page.waitForTimeout(400);
    expect(await axe(page), view).toEqual([]);
    for (const scheme of ["light", "dark"] as const) {
      await page.emulateMedia({ colorScheme: scheme });
      for (const [size, width, height] of [["desktop", 1440, 900], ["mobile", 390, 844]] as const) {
        await page.setViewportSize({ width, height });
        expect(await page.evaluate(() => document.documentElement.scrollWidth), `${view} ${size}`).toBeLessThanOrEqual(width);
        await page.screenshot({ path: `${output}/web-${view}-${scheme}-${size}.png`, fullPage: size === "mobile", animations: "disabled" });
      }
    }
    await page.emulateMedia({ colorScheme: "light" });
    await page.setViewportSize({ width: 1440, height: 900 });
  }
});
