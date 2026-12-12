#!/usr/bin/env bash
set -euo pipefail

# Copies the module's release files into the dev site's module folder, replacing the copy there and any
# version folder an update left, so the site runs the working tree on writable files, as a real site does.
# smartcars-config.php and the test keys mounted there are kept.

DEV_DIR="$(cd "$(dirname "$0")" && pwd)"
MODULE_DIR="$(dirname "$DEV_DIR")"
TARGET="$DEV_DIR/.phpvms/site/smartcars"
FILES=(api.php .htaccess smartcars-config.sample.php LICENSE README.md)

mkdir -p "$TARGET"
for file in "${FILES[@]}"; do
    rm -f "$TARGET/$file"
done
find "$TARGET" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*.[0-9]*.[0-9]*' -exec rm -rf {} +

for file in "${FILES[@]}"; do
    cp "$MODULE_DIR/$file" "$TARGET/$file"
done
find "$MODULE_DIR" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*.[0-9]*.[0-9]*' -exec cp -R {} "$TARGET/" \;
# The web server writes them as another user on a Linux host.
chmod -R a+rwX "$TARGET"
