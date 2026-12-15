NUDGE_BODY='{"reason":"release","tag":"v2.2.1"}'
READONLY_MODULE_URL="${MODULE_URL/\/smartcars\//\/smartcars-readonly\/}"
SAMPLES_CHECK_URL="${MODULE_URL%/smartcars/*}/smartcars-dev/module-verifier-samples-check.php?v=2.2.0"

auto_update_state() {
    sql "SELECT CONCAT_WS('|', IFNULL(lastNudgeAt, '-'), IFNULL(rolledBackVersion, '-'), IFNULL(lastResultVersion, '-'), IFNULL(lastResult, '-')) FROM smartCARS3_AutoUpdate WHERE id = 1"
}

auto_update_rows() {
    sql 'SELECT COUNT(*) FROM smartCARS3_AutoUpdate'
}

last_nudge_age() {
    sql 'SELECT UNIX_TIMESTAMP() - lastNudgeAt FROM smartCARS3_AutoUpdate WHERE id = 1'
}

reset_auto_update() {
    sql 'DELETE FROM smartCARS3_AutoUpdate'
}

nudged_seconds_ago() {
    sql "INSERT INTO smartCARS3_AutoUpdate (id, lastNudgeAt) VALUES (1, UNIX_TIMESTAMP() - $1)"
}

send_nudge() {
    request POST auto-update "$NUDGE_BODY" "" "${NUDGE_HEADERS[@]}"
    if [ "$STATUS" = 202 ]; then
        wait_for_auto_update
    fi
}

expect_capability_listed() {
    request GET /
    expect_status 200
    if [ "$(printf '%s' "$BODY" | jq -r '.capabilities | index("auto-update") != null')" != "$1" ]; then
        fail "auto-update listed in GET / should be $1: $BODY"
    fi
}

expect_no_nudge_recorded() {
    if [ "$(auto_update_rows)" != 0 ]; then
        fail "expected no auto-update state, got: $(auto_update_state)"
    fi
}

# The first module request that opens the database creates the state table.
login 1 password >/dev/null
# Every update these nudges start asks the fake GitHub, which has no release.
fake_github

check "auto-update is off by default: not listed, a signed nudge answers 200 and records nothing"
reset_auto_update
expect_capability_listed false
request OPTIONS auto-update
expect_header X-SmartCARS-Capability ""
sign_nudge "$NUDGE_BODY"
send_nudge
expect_status 200
expect_json .message 'Auto-update is disabled'
expect_no_nudge_recorded

check "autoUpdate set to a string reads as off"
reset_auto_update
set_module_config "'autoUpdate' => 'yes'"
expect_capability_listed false
sign_nudge "$NUDGE_BODY"
send_nudge
expect_status 200
expect_no_nudge_recorded

check "auto-update on: listed in GET /, on OPTIONS / and on OPTIONS auto-update"
reset_auto_update
set_module_config "'autoUpdate' => true"
expect_capability_listed true
request OPTIONS /
expect_header X-SmartCARS-Capability "auto-update, flight-phases, smartcars-tokens"
request OPTIONS auto-update
expect_status 200
expect_header X-SmartCARS-Capability auto-update

check "a valid nudge answers 202, records the nudge and starts the update"
reset_auto_update
set_module_config "'autoUpdate' => true"
sign_nudge "$NUDGE_BODY"
send_nudge
expect_status 202
expect_json .message 'Update started'
expect_header Content-Length "${#BODY}"
age=$(last_nudge_age)
if [ -z "$age" ] || [ "$age" -lt 0 ] || [ "$age" -gt 5 ]; then
    fail "lastNudgeAt is not now: age ${age:-<none>}"
fi
[ "$(sql 'SELECT lastResult FROM smartCARS3_AutoUpdate WHERE id = 1')" = 'skipped: no release published' ] || fail "the update did not run to its result: $(auto_update_state)"
expect_log 'smartCARS: auto-update started'
expect_no_log "$NUDGE_SIGNATURE"
expect_no_log "$NUDGE_BODY"

check "a second nudge within the hour answers 429 and leaves the last nudge time alone"
reset_auto_update
set_module_config "'autoUpdate' => true"
nudged_seconds_ago 3590
sign_nudge "$NUDGE_BODY"
send_nudge
expect_status 429
age=$(last_nudge_age)
if [ "$age" -lt 3590 ]; then
    fail "lastNudgeAt moved: age $age"
fi
expect_no_log 'smartCARS: auto-update started'

check "a nudge more than an hour after the last one answers 202"
reset_auto_update
set_module_config "'autoUpdate' => true"
nudged_seconds_ago 3601
sign_nudge "$NUDGE_BODY"
send_nudge
expect_status 202

check "two valid nudges at once: one 202, one 429, one update"
reset_auto_update
set_module_config "'autoUpdate' => true"
for round in 1 2 3 4 5; do
    reset_auto_update
    sign_nudge "$NUDGE_BODY"
    curl_headers=()
    for header in "${NUDGE_HEADERS[@]}"; do
        curl_headers+=(-H "$header")
    done
    mark_log
    for copy in 1 2; do
        curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' "${curl_headers[@]}" \
            --data "$NUDGE_BODY" "$MODULE_URL/auto-update" > "/tmp/nudge-race-$copy" &
    done
    wait
    wait_for_auto_update
    statuses=$(sort /tmp/nudge-race-1 /tmp/nudge-race-2 | tr '\n' ' ')
    if [ "$statuses" != "202 429 " ]; then
        fail "round $round answered $statuses"
    fi
    starts=$(log_since_mark | grep -cF 'smartCARS: auto-update started')
    if [ "$starts" != 1 ]; then
        fail "round $round started $starts updates"
    fi
done

check "a timestamp more than 300 s from the server clock answers 401"
reset_auto_update
set_module_config "'autoUpdate' => true"
sign_nudge "$NUDGE_BODY" offset=-360
send_nudge
expect_status 401
sign_nudge "$NUDGE_BODY" offset=360
send_nudge
expect_status 401
expect_no_nudge_recorded
sign_nudge "$NUDGE_BODY" offset=-240
send_nudge
expect_status 202

check "a timestamp that is not plain decimal digits answers 401, even signed"
reset_auto_update
set_module_config "'autoUpdate' => true"
sign_nudge "$NUDGE_BODY" "timestamp=+$(date +%s)"
send_nudge
expect_status 401
sign_nudge "$NUDGE_BODY" "timestamp=$(date +%s).0"
send_nudge
expect_status 401
expect_no_nudge_recorded

check "a bad signature, a signature over another body and a missing header answer 401"
reset_auto_update
set_module_config "'autoUpdate' => true"
sign_nudge "$NUDGE_BODY"
request POST auto-update "$NUDGE_BODY" "" "X-SmartCARS-Timestamp: $NUDGE_TIMESTAMP" "X-SmartCARS-Signature: bm90IGEgc2lnbmF0dXJl"
expect_status 401
expect_json .message 'Invalid signature'
request POST auto-update '{"reason":"daily","tag":null}' "" "${NUDGE_HEADERS[@]}"
expect_status 401
request POST auto-update "$NUDGE_BODY" "" "X-SmartCARS-Signature: $NUDGE_SIGNATURE"
expect_status 401
request POST auto-update "$NUDGE_BODY" "" "X-SmartCARS-Timestamp: $NUDGE_TIMESTAMP"
expect_status 401
request POST auto-update "$NUDGE_BODY"
expect_status 401
expect_no_nudge_recorded

check "the nudge route answers 405 to another method"
reset_auto_update
set_module_config "'autoUpdate' => true"
request GET auto-update
expect_status 405
expect_header Allow 'POST, OPTIONS, HEAD'

check "the dev nudge key is refused when the site is not the dev site"
reset_auto_update
set_module_config "'autoUpdate' => true"
sign_nudge "$NUDGE_BODY"
as_live_site
send_nudge
as_dev_site
expect_status 401
expect_no_nudge_recorded
send_nudge
expect_status 202
expect_log 'smartcars-nudge-test-key.pem is trusted on this dev site'

check "a nudge while an update holds the lock answers 429 and writes nothing"
reset_auto_update
set_module_config "'autoUpdate' => true"
lock_name="CONCAT('smartcars_', LEFT(MD5(DATABASE()), 8), '_auto_update')"
sql "SELECT GET_LOCK($lock_name, 0), SLEEP(3)" > /dev/null &
lock_holder=$!
for _ in $(seq 1 50); do
    [ "$(sql "SELECT IS_USED_LOCK($lock_name) IS NOT NULL")" = 1 ] && break
    sleep 0.1
done
sign_nudge "$NUDGE_BODY"
send_nudge
expect_status 429
wait "$lock_holder"
expect_no_nudge_recorded

check "installedModuleVersion answers the version GET / serves"
request GET /
served=$(printf '%s' "$BODY" | jq -r .apiVersion)
installed=$(curl -s "$SAMPLES_CHECK_URL" | jq -r .installedVersion)
[ -n "$served" ] && [ "$installed" = "$served" ] || fail "installedModuleVersion answered $installed, GET / serves $served"

check "Convex's samples answer as they say through the module's analysis and nudge verifiers"
reset_auto_update
STATUS=$(curl -s -o /tmp/check-body -w '%{http_code}' "$SAMPLES_CHECK_URL")
BODY=$(cat /tmp/check-body)
expect_status 200
expect_json '.failures | length' 0
expect_json '.nudgesVerified' 1
if [ "$STATUS" = 200 ]; then
    printf '%s' "$BODY" | jq -r '.failures[]' | sed 's/^/      /'
fi

check "a module folder that is not writable: not listed, a signed nudge answers 200 and records unsupported"
reset_auto_update
set_module_config "'autoUpdate' => true"
MODULE_URL="$READONLY_MODULE_URL" expect_capability_listed false
MODULE_URL="$READONLY_MODULE_URL" request OPTIONS auto-update
expect_header X-SmartCARS-Capability ""
sign_nudge "$NUDGE_BODY"
MODULE_URL="$READONLY_MODULE_URL" send_nudge
expect_status 200
expect_json .message 'Auto-update is not supported on this server (not_writable)'
[ "$(auto_update_state | cut -d'|' -f1,4)" = '-|unsupported (not_writable)' ] || fail "expected only the unsupported result, got: $(auto_update_state)"
expect_capability_listed true
