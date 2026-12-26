#!/usr/bin/env bash
set -euo pipefail

# Builds the release archives the auto-update checks install (dev/checks/auto_update.sh), served by the dev
# site's fake GitHub: the working tree as the next two patch versions, each from a scratch copy whose version
# folder is renamed and whose api.php serves that version, through dev/build-release.sh as a real release is.

DEV_DIR="$(cd "$(dirname "$0")" && pwd)"
MODULE_DIR="$(dirname "$DEV_DIR")"
OUT_DIR="$DEV_DIR/.phpvms/releases"

current=$(sed -n "s/.*\$defaultVersion = '\([0-9]*\.[0-9]*\.[0-9]*\)';.*/\1/p" "$MODULE_DIR/api.php")
if [ -z "$current" ] || [ ! -d "$MODULE_DIR/$current" ]; then
    echo "build-test-releases.sh: api.php names no version folder" >&2
    exit 1
fi
prefix="${current%.*}"
patch="${current##*.}"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR"/*.zip

for bump in 1 2; do
    version="$prefix.$((patch + bump))"
    copy="$scratch/$version"
    mkdir "$copy"
    (cd "$MODULE_DIR" && git ls-files -co --exclude-standard -z) | while IFS= read -r -d '' file; do
        [ -f "$MODULE_DIR/$file" ] || continue
        mkdir -p "$copy/$(dirname "$file")"
        cp "$MODULE_DIR/$file" "$copy/$file"
    done
    mv "$copy/$current" "$copy/$version"
    sed "s/\$defaultVersion = '$current';/\$defaultVersion = '$version';/" "$copy/api.php" > "$copy/api.php.new"
    mv "$copy/api.php.new" "$copy/api.php"
    git -C "$copy" init -q
    git -C "$copy" add -A
    git -C "$copy" -c user.name=dev -c user.email=dev@example.invalid -c commit.gpgsign=false commit -q --no-verify -m "test release $version"
    "$copy/dev/build-release.sh" "$version" > /dev/null
    cp "$copy/dist/smartcars-phpvms5-api-$version.zip" "$OUT_DIR/"
done
