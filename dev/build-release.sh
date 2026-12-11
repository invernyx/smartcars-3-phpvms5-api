#!/usr/bin/env bash
set -euo pipefail

if [ $# -ne 1 ]; then
    echo "Usage: dev/build-release.sh VERSION" >&2
    exit 2
fi
VERSION="$1"
MODULE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$MODULE_DIR"

if [ ! -d "$VERSION" ]; then
    echo "No version folder $VERSION/" >&2
    exit 1
fi
version_folders=$(find . -maxdepth 1 -type d -name '[0-9]*.[0-9]*.[0-9]*' | sed 's#^\./##' | sort)
if [ "$version_folders" != "$VERSION" ]; then
    echo "Refusing to build: expected only $VERSION/, found:" $version_folders >&2
    exit 1
fi

files=(api.php .htaccess LICENSE README.md)
if [ -f smartcars-config.sample.php ]; then
    files+=(smartcars-config.sample.php)
fi

archive="dist/smartcars-phpvms5-api-$VERSION.zip"
mkdir -p dist
rm -f "$archive"
zip -qr "$archive" "${files[@]}" "$VERSION" -x '*.DS_Store'
echo "Wrote $archive"
