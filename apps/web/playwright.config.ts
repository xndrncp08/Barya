import { defineConfig, devices } from "@playwright/test";

const device = process.env.BARYA_BROWSER === "webkit" ? "Desktop Safari" : "Desktop Chrome";
const port = Number(process.env.BARYA_BROWSER_PORT ?? "3317");
export default defineConfig({
  testDir: "./tests",
  fullyParallel: false,
  workers: 1,
  retries: 0,
  use: {
    ...devices[device],
    baseURL: `http://127.0.0.1:${port}`,
    trace: "retain-on-failure",
  },
  webServer: {
    command: `npm run start -- -H 127.0.0.1 -p ${port}`,
    url: `http://127.0.0.1:${port}/workspace`,
    reuseExistingServer: false,
    env: { BARYA_ENABLE_DEMO: "1" },
  },
});
