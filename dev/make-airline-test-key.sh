#!/usr/bin/env bash
set -euo pipefail

# Makes the P-256 pair the dev site's signed requests use. The public half (dev/airline-test-key.pem) is
# mounted into the module's folder, where the module trusts it as airline-dev-test; the private half
# (dev/airline-test-private.pem) signs the checks' requests in the web container. Neither is committed.

DEV_DIR="$(cd "$(dirname "$0")" && pwd)"
PRIVATE_KEY="$DEV_DIR/airline-test-private.pem"
PUBLIC_KEY="$DEV_DIR/airline-test-key.pem"

umask 077
openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$PRIVATE_KEY"
openssl pkey -in "$PRIVATE_KEY" -pubout -out "$PUBLIC_KEY"
# The web container reads both as another user.
chmod 644 "$PRIVATE_KEY" "$PUBLIC_KEY"
echo "Wrote $PUBLIC_KEY and $PRIVATE_KEY; run dev/setup.sh again if the site is up"
