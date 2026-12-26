MODULE_URL="${MODULE_URL:-http://web/smartcars/api/phpvms5}"
OVERRIDES_FILE=/overrides/overrides.php
LIVE_SITE_FILE=/overrides/live-site
MODULE_CONFIG_FILE=/module-root/smartcars-config.php
SIGNER_URL="${MODULE_URL%/smartcars/*}/smartcars-dev/sign-request.php"
NUDGE_SIGNER_URL="${MODULE_URL%/smartcars/*}/smartcars-dev/sign-nudge.php"
SITE_SCRIPT_URL="${MODULE_URL#*://}/"
LOG_FILE=/logs/php-error.log
MAIL_FILE=/logs/mail.log
MYSQL=(mysql --skip-ssl -h db -u phpvms -pphpvms phpvms)

PASS_COUNT=0
FAIL_COUNT=0
CURRENT_CHECK=
CURRENT_FAILED=0
STATUS=
BODY=
LOG_OFFSET=0
MAIL_OFFSET=0
SIGNED_KEY_ID=
SIGNED_SIGNATURE=
SIGNED_NONCE=
SIGNED_EXPIRES=
SIGNED_HEADERS=()
NUDGE_TIMESTAMP=
NUDGE_SIGNATURE=
NUDGE_HEADERS=()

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
    shift $(($# < 4 ? $# : 4))
    local args=(-s --path-as-is -D /tmp/check-headers -w '%{http_code}')
    if [ "$method" = HEAD ]; then
        # Without -I curl waits for a body a HEAD answer never sends; -I also prints the headers in its place.
        args+=(-I -o /dev/null)
    else
        args+=(-o /tmp/check-body -X "$method")
    fi
    if [ -n "$body" ]; then
        args+=(-H 'Content-Type: application/json' --data "$body")
    fi
    if [ -n "$session" ]; then
        args+=(-H "Authorization: Bearer $session")
    fi
    local header
    for header in "$@"; do
        args+=(-H "$header")
    done
    path="${path#/}"
    : > /tmp/check-body
    : > /tmp/check-headers
    mark_log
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

response_header() {
    tr -d '\r' < /tmp/check-headers | awk -v name="$1" 'BEGIN { name = tolower(name) } { colon = index($0, ":"); if (colon > 0 && tolower(substr($0, 1, colon - 1)) == name) { value = substr($0, colon + 1); sub(/^[ \t]+/, "", value); print value } }' | tail -n 1
}

expect_header() {
    local actual
    actual=$(response_header "$1")
    if [ "$actual" != "$2" ]; then
        fail "expected header $1 = $2, got ${actual:-<none>}"
    fi
}

mark_log() {
    LOG_OFFSET=0
    if [ -f "$LOG_FILE" ]; then
        LOG_OFFSET=$(wc -c < "$LOG_FILE")
    fi
    MAIL_OFFSET=0
    if [ -f "$MAIL_FILE" ]; then
        MAIL_OFFSET=$(wc -c < "$MAIL_FILE")
    fi
}

mail_since_mark() {
    if [ -f "$MAIL_FILE" ]; then
        tail -c "+$((MAIL_OFFSET + 1))" "$MAIL_FILE"
    fi
}

log_since_mark() {
    if [ -f "$LOG_FILE" ]; then
        tail -c "+$((LOG_OFFSET + 1))" "$LOG_FILE"
    fi
}

expect_log() {
    if ! log_since_mark | grep -qF -- "$1"; then
        fail "expected a log line holding: $1"
    fi
}

expect_no_log() {
    if log_since_mark | grep -qF -- "$1"; then
        fail "expected no log line holding: $1"
    fi
}

signed_headers() {
    SIGNED_HEADERS=(
        "X-SmartCARS-Key-Id: $SIGNED_KEY_ID"
        "X-SmartCARS-Signature: $SIGNED_SIGNATURE"
        "X-SmartCARS-Nonce: $SIGNED_NONCE"
        "X-SmartCARS-Expires: $SIGNED_EXPIRES"
    )
}

sign_request() {
    local purpose="$1" body="$2" override signed has_script_url=0
    shift 2
    local args=(--url-query "purpose=$purpose")
    for override in "$@"; do
        case "$override" in scriptUrl=*) has_script_url=1 ;; esac
        args+=(--url-query "$override")
    done
    if [ "$has_script_url" -eq 0 ]; then
        args+=(--url-query "scriptUrl=$SITE_SCRIPT_URL")
    fi
    signed=$(curl -s -X POST "${args[@]}" -H 'Content-Type: application/octet-stream' --data-binary "$body" "$SIGNER_URL")
    if ! SIGNED_SIGNATURE=$(printf '%s' "$signed" | jq -er '.signature' 2>/dev/null); then
        echo "sign_request: $SIGNER_URL answered: $signed" >&2
        exit 2
    fi
    SIGNED_KEY_ID=$(printf '%s' "$signed" | jq -r '.keyId')
    SIGNED_NONCE=$(printf '%s' "$signed" | jq -r '.nonce')
    SIGNED_EXPIRES=$(printf '%s' "$signed" | jq -r '.expires')
    signed_headers
}

sign_nudge() {
    local body="$1" override signed
    shift
    local args=()
    for override in "$@"; do
        args+=(--url-query "$override")
    done
    signed=$(curl -s -X POST "${args[@]}" -H 'Content-Type: application/octet-stream' --data-binary "$body" "$NUDGE_SIGNER_URL")
    if ! NUDGE_SIGNATURE=$(printf '%s' "$signed" | jq -er '.signature' 2>/dev/null); then
        echo "sign_nudge: $NUDGE_SIGNER_URL answered: $signed" >&2
        exit 2
    fi
    NUDGE_TIMESTAMP=$(printf '%s' "$signed" | jq -r '.timestamp')
    NUDGE_HEADERS=("X-SmartCARS-Timestamp: $NUDGE_TIMESTAMP" "X-SmartCARS-Signature: $NUDGE_SIGNATURE")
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

# Polls until QUERY answers 1, every 0.1 s for at most TRIES tries (50 by default); else fails the check with MESSAGE.
wait_for_sql() {
    local query="$1" message="$2" tries="${3:-50}" _
    for _ in $(seq 1 "$tries"); do
        [ "$(sql "$query")" = 1 ] && return 0
        sleep 0.1
    done
    fail "$message"
    return 1
}

drop_module_tables() {
    local tables
    tables=$(sql "SELECT GROUP_CONCAT(TABLE_NAME) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME LIKE 'smartCARS3\\_%'")
    if [ -n "$tables" ] && [ "$tables" != NULL ]; then
        sql "DROP TABLE $tables"
    fi
}

table_exists() {
    [ "$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$1'")" = 1 ]
}

# A run interrupted while a check had a table renamed away leaves it under its scratch name.
restore_renamed_tables() {
    local pair table scratch
    for pair in phpvms_bids:phpvms_bids_off phpvms_pireps:phpvms_pireps_off smartCARS3_Flights:smartCARS3_FlightsAway smartCARS3_Sessions:smartCARS3_SessionsAway smartCARS3_SignedNonces:smartCARS3_SignedNoncesAway smartCARS3_Tokens:smartCARS3_TokensAway; do
        table=${pair%%:*}
        scratch=${pair#*:}
        table_exists "$scratch" || continue
        if table_exists "$table"; then
            sql "DROP TABLE $scratch"
        else
            sql "RENAME TABLE $scratch TO $table"
        fi
    done
}

# The same for a column a check renamed away.
restore_renamed_columns() {
    if [ "$(sql "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND COLUMN_NAME = 'headingAway'")" = 1 ]; then
        sql "ALTER TABLE smartCARS3_OngoingFlights CHANGE headingAway heading FLOAT NOT NULL"
    fi
}

reset_fixtures() {
    restore_renamed_tables
    restore_renamed_columns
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
    rm -f "$OVERRIDES_FILE" "$LIVE_SITE_FILE"
}

as_live_site() {
    touch "$LIVE_SITE_FILE"
}

as_dev_site() {
    rm -f "$LIVE_SITE_FILE"
}

set_module_config() {
    printf '<?php\nreturn array(%s);\n' "$1" > "$MODULE_CONFIG_FILE"
}

clear_module_config() {
    rm -f "$MODULE_CONFIG_FILE"
}

AUTO_UPDATE_LOCK_SQL="CONCAT('smartcars_', LEFT(MD5(DATABASE()), 8), '_auto_update')"
FAKE_GITHUB_URL="${MODULE_URL%/smartcars/*}/smartcars-dev/fake-github.php"

# What the dev site's fake GitHub answers from now on (dev/checks/fake-github.php); no argument: no release.
fake_github() {
    local answer body="${1:-}"
    [ -n "$body" ] || body='{}'
    answer=$(curl -s -X POST -H 'Content-Type: application/json' --data "$body" "$FAKE_GITHUB_URL/admin")
    if ! printf '%s' "$answer" | jq -e '.hits' >/dev/null 2>&1; then
        echo "fake_github: $FAKE_GITHUB_URL/admin answered: $answer" >&2
        exit 2
    fi
}

fake_github_hits() {
    curl -s "$FAKE_GITHUB_URL/admin" | jq -r ".hits.$1"
}

# The update runs after the nudge's 202: wait until it released its lock and wrote its result.
wait_for_auto_update() {
    local _
    for _ in $(seq 1 600); do
        if [ "$(sql "SELECT IS_USED_LOCK($AUTO_UPDATE_LOCK_SQL) IS NULL AND (SELECT COUNT(*) FROM smartCARS3_AutoUpdate WHERE id = 1 AND lastResult IS NOT NULL) = 1")" = 1 ]; then
            return 0
        fi
        sleep 0.1
    done
    fail "the update did not end within 60 s"
    return 1
}
