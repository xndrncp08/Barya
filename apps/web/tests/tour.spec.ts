import { expect, test, type Page } from "@playwright/test";
import { axe, openSample } from "./support";

// A design review tour: every workspace view at desktop and phone widths, light and dark, with axe.
// Run with BARYA_TOUR=<output directory>; ordinary runs skip it.
const output = process.env.BARYA_TOUR;
test.skip(!output, "Set BARYA_TOUR to a directory to capture the design tour.");

const views = ["overview", "inbox", "wallet", "autopilot", "work", "paycheques", "future", "gravity", "goals", "chronos", "multiverse", "decisions"];

// Let the browser paint the new media query and viewport before measuring or running axe.
async function paint(page: Page) {
  await page.evaluate(() => new Promise<void>((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
}

test("design tour", async ({ page }) => {
  test.setTimeout(240_000);
  await page.emulateMedia({ reducedMotion: "reduce" });
  await page.goto("/workspace");
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
  for (const scheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme: scheme, reducedMotion: "reduce" });
    await page.setViewportSize({ width: 1440, height: 900 });
    await paint(page);
    await page.screenshot({ path: `${output}/web-signin-${scheme}-desktop.png`, animations: "disabled" });
    await page.setViewportSize({ width: 390, height: 844 });
    await paint(page);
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
      await page.emulateMedia({ colorScheme: scheme, reducedMotion: "reduce" });
      for (const [size, width, height] of [["desktop", 1440, 900], ["mobile", 390, 844]] as const) {
        await page.setViewportSize({ width, height });
        await paint(page);
        await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth), { message: `${view} ${size}` }).toBeLessThanOrEqual(width);
        if (scheme === "dark" || size === "mobile") expect(await axe(page), `${view} ${scheme} ${size}`).toEqual([]);
        await page.screenshot({ path: `${output}/web-${view}-${scheme}-${size}.png`, fullPage: size === "mobile", animations: "disabled" });
        if (view === "overview") {
          await page.getByRole("button", { name: "Account", exact: true }).click();
          await expect(page.getByRole("heading", { name: "Settings" })).toBeVisible();
          expect(await axe(page), `settings ${scheme} ${size}`).toEqual([]);
          await page.screenshot({ path: `${output}/web-settings-${scheme}-${size}.png`, animations: "disabled" });
          await page.keyboard.press("Escape");
        }
      }
    }
    await page.emulateMedia({ colorScheme: "light" });
    await page.setViewportSize({ width: 1440, height: 900 });
  }
});
