#!/bin/sh
# Build phase for the Barya app. A build for a real iPhone needs the hosted HTTPS API, or a local test server that is
# running now. Otherwise settings left over from local testing install an app that can never connect.
set -eu
[ "${PLATFORM_NAME:-}" = iphoneos ] || exit 0
case "${BARYA_API_URL:-}" in
    https://?*) exit 0 ;;
    http://?*) if curl -fs -o /dev/null --max-time 3 "$BARYA_API_URL/healthz"; then exit 0; fi
        echo "error: This build would use the local test server at $BARYA_API_URL, which is not running." >&2 ;;
    *) echo "error: This build has no Barya server address." >&2 ;;
esac
echo "error: Run scripts/configure-device-staging.sh for hosted staging, or keep scripts/with-device-wallet.sh running for local testing." >&2
exit 1
