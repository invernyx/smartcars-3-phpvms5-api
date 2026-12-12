#!/usr/bin/env bash
set -uo pipefail

DEV_DIR="$(cd "$(dirname "$0")" && pwd)"
COMPOSE=(docker compose -f "$DEV_DIR/docker-compose.yml")

"$DEV_DIR/sync-module.sh" || exit 1
"$DEV_DIR/build-test-releases.sh" || exit 1

"${COMPOSE[@]}" exec -T web sh -c '
    cd /var/www/html/smartcars || exit 1
    failed=0
    count=0
    for file in api.php $(find [0-9]*.[0-9]*.[0-9]* -name "*.php" | sort); do
        count=$((count + 1))
        if ! output=$(php -l "$file" 2>&1); then
            failed=1
            echo "FAIL  php -l $file"
            echo "$output" | sed "s/^/      /"
        fi
    done
    [ "$failed" -eq 0 ] && echo "PASS  php -l on PHP $(php -r "echo PHP_VERSION;") ($count files)"
    exit "$failed"
'
lint_status=$?

"${COMPOSE[@]}" --progress quiet run --rm --quiet-build checks "$@"
checks_status=$?

[ "$lint_status" -eq 0 ] && [ "$checks_status" -eq 0 ]
