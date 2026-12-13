#!/bin/sh
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || { [ "${2:-scenarios}" != scenarios ] && [ "$2" != decisions ] && [ "$2" != inbox ] && [ "$2" != autopilot ] && [ "$2" != promotion ]; }; then
    echo "Usage: scripts/with-local-wallet.sh $0 simulator-udid [scenarios|decisions|inbox|autopilot|promotion]" >&2
    exit 2
fi
: "${BARYA_API_URL:?Use scripts/with-local-wallet.sh}"
: "${BARYA_DEMO_TOKEN:?Use scripts/with-local-wallet.sh}"
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
mkdir -p .barya-local
report=$(mktemp -d "$root/.barya-local/cross-device.XXXXXX")
sandbox=$(mktemp -d /tmp/barya-ios.XXXXXX)
web_pid=
observer_pid=
cleanup() {
    if [ -n "$observer_pid" ]; then kill "$observer_pid" 2>/dev/null || true; wait "$observer_pid" 2>/dev/null || true; fi
    if [ -n "$web_pid" ]; then kill "$web_pid" 2>/dev/null || true; wait "$web_pid" 2>/dev/null || true; fi
    rm -rf -- "$sandbox"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export BARYA_PAIR_MODE="${2:-wallet}"
destination="platform=iOS Simulator,id=$1"
xcodebuild -project apps/ios/Barya.xcodeproj -scheme Barya -destination "$destination" \
    -derivedDataPath "$sandbox/build" -parallel-testing-enabled NO -quiet build-for-testing
run_file=$(find "$sandbox/build/Build/Products" -name '*.xctestrun' -print -quit)
# Installing over an ended Live Activity makes iOS relaunch the app in the background, ahead of the test host.
app=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$sandbox/build/Build/Products/Debug-iphonesimulator/Barya.app/Info.plist")
xcrun simctl bootstatus "$1" -b >/dev/null
xcrun simctl uninstall "$1" "$app"
python3 - "$run_file" <<'PY'
import os
import plistlib
import sys

path = sys.argv[1]
with open(path, "rb") as source:
    tests = plistlib.load(source)
target = tests.get("BaryaUITests")
if target is None:
    target = next(t for c in tests["TestConfigurations"] for t in c["TestTargets"] if t["BlueprintName"] == "BaryaUITests")
environment = target.setdefault("EnvironmentVariables", {})
environment["BARYA_PAIR_MODE"] = os.environ["BARYA_PAIR_MODE"]
environment["BARYA_TEST_API_URL"] = os.environ["BARYA_API_URL"]
environment["BARYA_TEST_DEMO_TOKEN"] = os.environ["BARYA_DEMO_TOKEN"]
with open(path, "wb") as destination:
    plistlib.dump(tests, destination)
PY
port="${BARYA_PAIR_WEB_PORT:-3318}"
node_modules/.bin/next start apps/web -H 127.0.0.1 -p "$port" >"$report/web.log" 2>&1 &
web_pid=$!
url="http://127.0.0.1:$port/workspace"
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if curl --max-time 1 -fsS "$url" >/dev/null 2>&1; then break; fi
    if ! kill -0 "$web_pid" 2>/dev/null; then cat "$report/web.log" >&2; exit 1; fi
    sleep 1
done
if [ "$BARYA_PAIR_MODE" != wallet ]; then
    node "$root/scripts/verify-${BARYA_PAIR_MODE%s}-sync.mjs" "$url" "$report" >"$report/browser.log" 2>&1 &
else
node --input-type=module - "$url" "$report" >"$report/browser.log" 2>&1 <<'JS' &
import { chromium } from "@playwright/test";
import { writeFile } from "node:fs/promises";

const [url, report] = process.argv.slice(2);
const browser = await chromium.launch();
try {
  const page = await browser.newPage();
  await page.goto(url);
  await page.getByRole("button", { name: "Open sample workspace" }).click();
  await page.getByRole("heading", { name: "Today", exact: true }).waitFor({ state: "visible" });
  let feedRequests = 0;
  let snapshotRequests = 0;
  page.on("request", (request) => {
    const path = new URL(request.url()).pathname;
    if (path === "/api/wallet/feed") feedRequests++;
    if (path === "/api/wallet") snapshotRequests++;
  });
  const row = page.getByRole("button", { name: /^Native QA [A-F0-9]{8}$/ });
  if (await row.count()) throw new Error("The shared database must start from a fresh sample.");
  await writeFile(report + "/browser-ready", "ready\n");
  await row.waitFor({ state: "visible", timeout: 180_000 });
  if (!feedRequests || snapshotRequests) throw new Error("Browser catch-up must use the feed after the initial snapshot.");
  console.log("The open browser received the native account through the incremental feed without a reload or full snapshot.");
  await page.screenshot({ path: report + "/browser-synced.png", fullPage: true });
} finally {
  await browser.close();
}
JS
fi
observer_pid=$!
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    if [ -f "$report/browser-ready" ]; then break; fi
    if ! kill -0 "$observer_pid" 2>/dev/null; then cat "$report/browser.log" >&2; exit 1; fi
    sleep 1
done
test -f "$report/browser-ready"
set --
if [ "$BARYA_PAIR_MODE" = scenarios ]; then
    set -- -only-testing:BaryaTests -only-testing:BaryaUITests/WalletUITests/testSavedScenarioRoundTrip -only-testing:BaryaUITests/WalletUITests/testChronosAndReadOnlyComparisons
elif [ "$BARYA_PAIR_MODE" = decisions ]; then
    set -- -only-testing:BaryaTests -only-testing:BaryaUITests/WalletUITests/testDecisionLabRoundTrip
elif [ "$BARYA_PAIR_MODE" = inbox ]; then
    set -- -only-testing:BaryaTests -only-testing:BaryaUITests/WalletUITests/testInboxRoundTrip
elif [ "$BARYA_PAIR_MODE" = autopilot ]; then
    set -- -only-testing:BaryaTests -only-testing:BaryaUITests/WalletUITests/testAutopilotRoundTrip
elif [ "$BARYA_PAIR_MODE" = promotion ]; then
    set -- -only-testing:BaryaTests -only-testing:BaryaUITests/WalletUITests/testPromotionRoundTrip
fi
xcodebuild "$@" -xctestrun "$run_file" -destination "$destination" -parallel-testing-enabled NO \
    -resultBundlePath "$report/Simulator.xcresult" -quiet test-without-building
wait "$observer_pid"
observer_pid=
cat "$report/browser.log"
xcrun xcresulttool export attachments --path "$report/Simulator.xcresult" --output-path "$report/native-screenshots" --filter '*.png'
echo "Cross-device artifacts: $report"
