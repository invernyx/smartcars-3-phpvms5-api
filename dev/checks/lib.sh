MODULE_URL="${MODULE_URL:-http://web/smartcars/api/phpvms5}"
OVERRIDES_FILE=/overrides/overrides.php
MYSQL=(mysql --skip-ssl -h db -u phpvms -pphpvms phpvms)

PASS_COUNT=0
FAIL_COUNT=0
CURRENT_CHECK=
CURRENT_FAILED=0
STATUS=
BODY=

check() {
    finish_check
    CURRENT_CHECK="$1"
    CURRENT_FAILED=0
}

finish_check() {
    if [ -z "$CURRENT_CHECK" ]; then
        return
    fi
    if [ "$CURRENT_FAILED" -eq 0 ]; then
        PASS_COUNT=$((PASS_COUNT + 1))
        echo "PASS  $CURRENT_CHECK"
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        echo "FAIL  $CURRENT_CHECK"
    fi
    CURRENT_CHECK=
}

fail() {
    CURRENT_FAILED=1
    echo "      $1"
}

request() {
    local method="$1" path="$2" body="${3:-}" session="${4:-}"
    local args=(-s --path-as-is -o /tmp/check-body -w '%{http_code}' -X "$method")
    if [ -n "$body" ]; then
        args+=(-H 'Content-Type: application/json' --data "$body")
    fi
    if [ -n "$session" ]; then
        args+=(-H "Authorization: Bearer $session")
    fi
    path="${path#/}"
    : > /tmp/check-body
    STATUS=$(curl "${args[@]}" "$MODULE_URL/$path")
    BODY=$(cat /tmp/check-body)
}

expect_status() {
    if [ "$STATUS" != "$1" ]; then
        fail "expected status $1, got $STATUS: $BODY"
    fi
}

expect_json() {
    local filter="$1" expected="$2" actual
    if ! actual=$(printf '%s' "$BODY" | jq -r "$filter" 2>/dev/null); then
        fail "body is not JSON for $filter: $BODY"
        return
    fi
    if [ "$actual" != "$expected" ]; then
        fail "expected $filter = $expected, got $actual"
    fi
}

expect_empty_body() {
    if [ -n "$BODY" ]; then
        fail "expected an empty body, got: $BODY"
    fi
}

login() {
    request POST "pilot/login?username=$1" "$(jq -nc --arg password "$2" '{password: $password}')"
    if [ "$STATUS" != 200 ]; then
        echo "login as $1 failed with status $STATUS: $BODY" >&2
        return 1
    fi
    printf '%s' "$BODY" | jq -r '.session'
}

sql() {
    "${MYSQL[@]}" -N -B -e "$1"
}

reset_fixtures() {
    if ! "${MYSQL[@]}" < /seed.sql; then
        echo "reset_fixtures: loading seed.sql failed" >&2
        exit 2
    fi
}

set_config() {
    if [ ! -f "$OVERRIDES_FILE" ]; then
        echo '<?php' > "$OVERRIDES_FILE"
    fi
    echo "Config::Set('$1', $2);" >> "$OVERRIDES_FILE"
}

clear_config() {
    rm -f "$OVERRIDES_FILE"
}
