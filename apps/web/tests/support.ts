import AxeBuilder from "@axe-core/playwright";
import { expect, type Locator, type Page } from "@playwright/test";
import { randomUUID } from "node:crypto";
import type { Draft, Wallet } from "../lib/model";

const apiURL = process.env.BARYA_API_URL!;
const token = process.env.BARYA_DEMO_TOKEN!;

export async function openSample(page: Page) {
  await page.goto("/workspace");
  await page.getByRole("button", { name: "Open sample workspace" }).click();
  await expect(page.getByRole("heading", { name: "Today", exact: true })).toBeVisible();
}

export async function backend(path: string, body?: unknown) {
  const url = new URL(path, apiURL);
  if (!["localhost", "127.0.0.1", "[::1]"].includes(url.hostname)) throw new Error("Browser tests require a loopback synthetic backend.");
  return fetch(url, {
    method: body === undefined ? "GET" : "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

export async function readWallet() {
  const response = await backend("/v1/wallet");
  expect(response.ok).toBeTruthy();
  return response.json() as Promise<Wallet>;
}

export async function remoteChange(draft: Draft) {
  for (let attempt = 0; attempt < 3; attempt++) {
    const { version } = await readWallet();
    const id = randomUUID();
    const response = await backend("/v1/wallet/mutations", { id, expectedVersion: version, ...draft });
    if (response.ok) return id;
    if (response.status !== 409) throw new Error(await response.text());
  }
  throw new Error("Sample wallet stayed busy.");
}


export async function axe(page: Page) {
  return (await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa"]).analyze()).violations;
}

// Full pages, or an open dialog from its top and its end, at MacBook and iPhone widths.
export async function capture(page: Page, path: string, dialog?: Locator) {
  for (const [name, width, height] of [["desktop", 1440, 900], ["mobile", 390, 844]] as const) {
    await page.setViewportSize({ width, height });
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width);
    if (!dialog) await page.screenshot({ path: `${path}-${name}.png`, fullPage: true, animations: "disabled" });
    else for (const end of [false, true]) {
      await dialog.evaluate((element, toEnd) => { element.scrollTop = toEnd ? element.scrollHeight : 0; }, end);
      await page.screenshot({ path: `${path}-${name}-${end ? "end" : "top"}.png`, animations: "disabled" });
    }
  }
  await page.setViewportSize({ width: 1440, height: 900 });
}

