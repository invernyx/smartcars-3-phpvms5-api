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

# The module checks a release with token_get_all before it switches to it, which only parses: php -l also
# compiles, on the oldest and the newest PHP the checks run on, in the images the dev site is built from.
if ! docker info > /dev/null 2>&1; then
    echo "Refusing to build: Docker is not available (docker info failed), and the release is checked with php -l in Docker" >&2
    exit 1
fi
for php_version in 7.0 7.4; do
    if ! lint_output=$(git archive --format=tar HEAD -- "${paths[@]}" | docker run --rm -i --quiet "php:$php_version-apache" sh -c '
        mkdir /release && tar -x -C /release && cd /release || exit 2
        failed=0
        for file in $(find . -name "*.php" | sort); do
            if ! output=$(php -l "$file" 2>&1); then
                failed=1
                echo "$file: $output"
            fi
        done
        exit "$failed"
    ' 2>&1); then
        echo "Refusing to build: php -l failed on PHP $php_version:" >&2
        printf '%s\n' "$lint_output" >&2
        exit 1
    fi
done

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
