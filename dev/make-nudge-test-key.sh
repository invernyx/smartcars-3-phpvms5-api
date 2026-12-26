#!/usr/bin/env bash
set -euo pipefail

# Makes the RSA pair the dev site's update nudges use. The public half (dev/nudge-test-key.pem) is mounted
# into the module's folder, where the module trusts it on the dev site only; the private half
# (dev/nudge-test-private.pem) signs the checks' nudges in the web container. Neither is committed.

DEV_DIR="$(cd "$(dirname "$0")" && pwd)"
PRIVATE_KEY="$DEV_DIR/nudge-test-private.pem"
PUBLIC_KEY="$DEV_DIR/nudge-test-key.pem"

umask 077
openssl genrsa -out "$PRIVATE_KEY" 2048 2>/dev/null
openssl rsa -in "$PRIVATE_KEY" -pubout -out "$PUBLIC_KEY" 2>/dev/null
# The web container reads both as another user.
chmod 644 "$PRIVATE_KEY" "$PUBLIC_KEY"
echo "Wrote $PUBLIC_KEY and $PRIVATE_KEY; run dev/setup.sh again if the site is up"
