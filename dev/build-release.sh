#!/usr/bin/env bash
set -euo pipefail

if [ $# -ne 1 ]; then
    echo "Usage: dev/build-release.sh VERSION" >&2
    exit 2
fi
VERSION="$1"
MODULE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$MODULE_DIR"

version_folders=$({ git ls-tree -d --name-only HEAD; find . -mindepth 1 -maxdepth 1 -type d | sed 's#^\./##'; } \
    | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -u || true)
if [ "$version_folders" != "$VERSION" ]; then
    echo "Refusing to build: expected only $VERSION/, found:" ${version_folders:-none} >&2
    exit 1
fi

paths=(api.php .htaccess LICENSE README.md)
if git cat-file -e HEAD:smartcars-config.sample.php 2>/dev/null; then
    paths+=(smartcars-config.sample.php)
fi
paths+=("$VERSION")

if [ -n "$(git status --porcelain --untracked-files=all -- "${paths[@]}")" ]; then
    echo "Refusing to build: uncommitted or untracked changes under the release paths:" >&2
    git status --short --untracked-files=all -- "${paths[@]}" >&2
    exit 1
fi

# The module reads its installed version from this line (installedModuleVersion), so an api.php without it could not update itself.
if ! git show HEAD:api.php | grep -qF "\$defaultVersion = '$VERSION';"; then
    echo "Refusing to build: api.php does not hold \$defaultVersion = '$VERSION';" >&2
    exit 1
fi

archive="dist/smartcars-phpvms5-api-$VERSION.zip"
mkdir -p dist
git archive --format=zip -o "$archive" HEAD -- "${paths[@]}"
# A key in the archive could be trusted by a site (smartcars-analysis-test-key.pem, smartcars-airline-test-key.pem): only the dev site may hold one.
if ! listing=$(unzip -Z1 "$archive"); then
    rm -f "$archive"
    echo "Refusing to build: the archive could not be listed to check it holds no .pem file (is unzip installed?)" >&2
    exit 1
fi
if printf '%s\n' "$listing" | grep -Ei '\.pem$' >/dev/null; then
    rm -f "$archive"
    echo "Refusing to build: the archive holds a .pem file" >&2
    exit 1
fi
echo "Wrote $archive"
