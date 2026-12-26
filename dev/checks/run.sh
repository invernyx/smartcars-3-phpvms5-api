#!/usr/bin/env bash
set -uo pipefail

CHECKS_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$CHECKS_DIR/lib.sh"

if [ $# -eq 0 ]; then
    areas=()
    for file in "$CHECKS_DIR"/*.sh; do
        name="$(basename "$file" .sh)"
        case "$name" in lib | run) continue ;; esac
        areas+=("$name")
    done
else
    areas=("$@")
fi

for area in "${areas[@]}"; do
    if [ ! -f "$CHECKS_DIR/$area.sh" ]; then
        echo "No check area named $area" >&2
        exit 2
    fi
done

trap 'clear_config; clear_module_config' EXIT

is_ready=0
for _ in $(seq 1 60); do
    if curl -s -o /dev/null "$MODULE_URL/" && sql 'SELECT 1' >/dev/null 2>&1; then
        is_ready=1
        break
    fi
    sleep 1
done
if [ "$is_ready" -eq 0 ]; then
    echo "The site at $MODULE_URL or its database is not ready after 60 s; start it with dev/setup.sh" >&2
    exit 2
fi

for area in "${areas[@]}"; do
    echo "== $area"
    reset_fixtures
    clear_config
    clear_module_config
    source "$CHECKS_DIR/$area.sh"
    finish_check
done

echo
echo "$PASS_COUNT passed, $FAIL_COUNT failed"
[ "$FAIL_COUNT" -eq 0 ]
