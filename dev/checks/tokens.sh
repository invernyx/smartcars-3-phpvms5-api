TOKEN_PATTERN='^sct_[A-Za-z0-9_-]{43}$'
DAY=86400
NOW=$(date +%s)
FAILED_LOG='smartCARS token request failed: '
UNKNOWN_TOKEN="sct_$(head -c 43 /dev/zero | tr '\0' 'U')"

signed() {
    local route="$1" purpose="$2" body="$3"
    sign_request "$purpose" "$body"
    request POST "$route" "$body" "" "${SIGNED_HEADERS[@]}"
}

exchange() {
    signed smartcars/token/exchange exchange "$1"
}

issue() {
    signed smartcars/token token "$1"
}

revoke() {
    signed smartcars/token/revoke revoke "$(jq -nc --arg token "$1" '{token: $token}')"
}

exchange_session() {
    exchange "$(jq -nc --arg apiKey "$1" '{apiKey: $apiKey}')"
}

issue_for() {
    if [ -n "${2:-}" ]; then
        issue "$(jq -nc --arg token "$1" --arg deviceId "$2" '{token: $token, deviceId: $deviceId}')"
    else
        issue "$(jq -nc --arg token "$1" '{token: $token}')"
    fi
}

answered_token() {
    printf '%s' "$BODY" | jq -r '.token'
}

token_hash() {
    printf '%s' "$1" | sha256sum | cut -d ' ' -f 1
}

token_rows() {
    sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE pilotID = $1"
}

is_stored() {
    [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE tokenHash = '$(token_hash "$1")'")" = 1 ]
}

expect_works() {
    request GET pilot/statistics "" "$1"
    expect_status 200
}

expect_refused() {
    request GET pilot/statistics "" "$1"
    expect_status 401
    expect_json .message 'The session provided is not valid'
}

expect_refusal() {
    expect_status "$1"
    expect_json .code "$2"
}

expect_shaped_token() {
    if ! printf '%s' "$(answered_token)" | grep -qE "$TOKEN_PATTERN"; then
        fail "expected a token of the sct_ form, got: $BODY"
    fi
}

expect_nothing_secret_logged() {
    local secret
    for secret in "$@"; do
        if [ -n "$secret" ] && [ "$secret" != null ]; then
            expect_no_log "$secret"
        fi
    done
}

restore_pilot() {
    local row salt password state
    row=$(grep -E "^ *\($1, '" /seed.sql)
    salt=$(printf '%s' "$row" | sed -nE "s/.*\)\), '([^']*)',.*/\1/p")
    state=$(printf '%s' "$row" | sed -nE "s/.*, ([0-9]+), ([0-9]+), NOW\(\).*/confirmed = \1, retired = \2/p")
    if [ -z "$salt" ] || [ -z "$state" ]; then
        echo "restore_pilot: pilot $1 not found in seed.sql" >&2
        exit 2
    fi
    sql "UPDATE phpvms_pilots SET password = MD5(CONCAT('password', '$salt')), salt = '$salt', $state WHERE pilotid = $1"
}

stored_session_for() {
    local session="ey.$1.$(head -c 24 /dev/urandom | base64 | tr -d '=\n' | tr '+/' '-_')"
    sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry, isHashed, saltFingerprint) SELECT pilotid, '$(token_hash "$session")', $((NOW + DAY)), 1, SHA2(CONCAT('smartcars-session|', password, '|', salt), 256) FROM phpvms_pilots WHERE pilotid = $1"
    printf '%s' "$session"
}

link_token_for() {
    local session
    session=$(stored_session_for "$1")
    exchange_session "$session"
    answered_token
}

book_flight() {
    sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES ($1, $2, NOW()); SELECT LAST_INSERT_ID();"
}

update_body() {
    jq -nc --argjson bid "$1" '{bidID: $bid, timeRemaining: 0.5, latitude: 42.36, longitude: -71.0, heading: 45, altitude: 1200, groundSpeed: 140, distanceRemaining: 5, route: ["DCT"], phase: "approach", network: "offline", aircraft: 1}'
}

run_housekeeping() {
    sql "DELETE FROM smartCARS3_Housekeeping"
}

session=$(login 1 password)

check "exchange from a session answers the pilot and a link token, and the session still works"
exchange "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey}')"
expect_status 200
expect_json .pilotId 1
expect_json '.pilotId | type' number
expect_json '[keys[]] | join(",")' pilotId,token
expect_shaped_token
link=$(answered_token)
expect_nothing_secret_logged "$link" "$session"
expect_works "$session"
if [ "$(sql "SELECT CONCAT(pilotID, ':', isLink, ':', deviceReference, ':', saltFingerprint = (SELECT SHA2(CONCAT('smartcars-session|', password, '|', salt), 256) FROM phpvms_pilots WHERE pilotid = 1)) FROM smartCARS3_Tokens WHERE tokenHash = '$(token_hash "$link")'")" != '1:1::1' ]; then
    fail "the link token is not stored as a hashed link row of pilot 1 bound to its salt"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE tokenHash = '$link'")" != 0 ]; then
    fail "the token is stored in clear"
fi

check "an unknown token costs no housekeeping"
sql "UPDATE smartCARS3_Housekeeping SET ranAt = 1"
expect_refused "$UNKNOWN_TOKEN"
if [ "$(sql "SELECT ranAt FROM smartCARS3_Housekeeping")" != 1 ]; then
    fail "an unknown token ran the housekeeping"
fi
expect_works "$link"
if [ "$(sql "SELECT ranAt >= $NOW FROM smartCARS3_Housekeeping")" != 1 ]; then
    fail "a known token did not run the due housekeeping"
fi

check "a token works wherever a session is"
expect_works "$link"
expect_json .pirepsFiled 1
request GET flights/bookings "" "$link"
expect_status 200
expect_nothing_secret_logged "$link"

check "exchange with a deviceId stores it as the token's device reference"
exchange "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey, deviceId: "linkdevice"}')"
expect_status 200
if [ "$(sql "SELECT deviceReference FROM smartCARS3_Tokens WHERE tokenHash = '$(token_hash "$(answered_token)")'")" != linkdevice ]; then
    fail "the device reference is not stored"
fi

check "exchange from a raw 1.0.x session row is refused: invalid_token"
raw_session="eyJ0eXAiOiJKV1QifQ.$(printf '%s' '{"sub":1,"exp":9999999999}' | base64 | tr -d '=\n').raw"
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry, saltFingerprint) SELECT pilotid, '$raw_session', 9999999999, SHA2(CONCAT('smartcars-session|', password, '|', salt), 256) FROM phpvms_pilots WHERE pilotid = 1"
expect_works "$raw_session"
exchange_session "$raw_session"
expect_refusal 401 invalid_token
expect_json .message 'Invalid Token'

check "exchange from a token, an unknown or an expired session is refused: invalid_token"
exchange_session "$link"
expect_refusal 401 invalid_token
exchange_session "ey.unknown.session"
expect_refusal 401 invalid_token
expired=$(stored_session_for 1)
sql "UPDATE smartCARS3_Sessions SET expiry = $((NOW - 10)) WHERE sessionID = '$(token_hash "$expired")'"
exchange_session "$expired"
expect_refusal 401 invalid_token

check "smartcars/token from the link token issues a device token"
issue_for "$link" phone
expect_status 200
expect_json .pilotId 1
expect_shaped_token
phone=$(answered_token)
expect_works "$phone"
expect_works "$link"
expect_nothing_secret_logged "$phone" "$link" phone
if [ "$(sql "SELECT CONCAT(isLink, ':', deviceReference) FROM smartCARS3_Tokens WHERE tokenHash = '$(token_hash "$phone")'")" != '0:phone' ]; then
    fail "the device token is not stored as a device row of phone"
fi

check "a device token also issues a token, and one without a deviceId has no device reference"
issue_for "$phone"
expect_status 200
other=$(answered_token)
expect_works "$other"
if [ "$(sql "SELECT CONCAT(isLink, ':', deviceReference) FROM smartCARS3_Tokens WHERE tokenHash = '$(token_hash "$other")'")" != '0:' ]; then
    fail "a token issued without deviceId has a device reference"
fi

check "a second token for the same deviceId ends the first"
issue_for "$link" phone
expect_status 200
phone_again=$(answered_token)
expect_refused "$phone"
expect_works "$phone_again"
expect_works "$other"

check "the 21st device token ends the oldest, the link token survives"
sql "DELETE FROM smartCARS3_Tokens WHERE pilotID = 1 AND isLink = 0"
issue_for "$link" device-0
first=$(answered_token)
sql "UPDATE smartCARS3_Tokens SET createdAt = createdAt - 1000 WHERE tokenHash = '$(token_hash "$first")'"
for index in $(seq 1 19); do
    issue_for "$link" "device-$index"
done
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE pilotID = 1 AND isLink = 0")" != 20 ]; then
    fail "20 device tokens were not all kept"
fi
expect_works "$first"
issue_for "$link" device-20
expect_status 200
newest=$(answered_token)
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE pilotID = 1 AND isLink = 0")" != 20 ]; then
    fail "the device tokens are not capped at 20"
fi
expect_refused "$first"
expect_works "$newest"
expect_works "$link"

check "the token just issued survives the cap even when the kept ones look newer"
sql "UPDATE smartCARS3_Tokens SET createdAt = $((NOW + 3600)) WHERE pilotID = 1 AND isLink = 0"
issue_for "$link" device-21
expect_status 200
future_issued=$(answered_token)
expect_works "$future_issued"
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE pilotID = 1 AND isLink = 0")" != 20 ]; then
    fail "the device tokens are not capped at 20"
fi
sql "UPDATE smartCARS3_Tokens SET createdAt = $NOW WHERE pilotID = 1 AND isLink = 0"
issue_for "$link" device-20
newest=$(answered_token)

check "another pilot's tokens are not counted against the cap"
second_link=$(link_token_for 7)
issue_for "$second_link" device-0
expect_status 200
expect_works "$newest"
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE pilotID = 1 AND isLink = 0")" != 20 ]; then
    fail "pilot 1 lost a token to pilot 7's issue"
fi

check "a failed issue keeps the device's old token and the evicted ones"
oldest_hash=$(sql "SELECT tokenHash FROM smartCARS3_Tokens WHERE pilotID = 1 AND isLink = 0 ORDER BY createdAt ASC, tokenHash ASC LIMIT 1")
sql "CREATE TRIGGER smartcars_check_refuse_token BEFORE INSERT ON smartCARS3_Tokens FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
issue_for "$link" device-new
expect_refusal 500 token_failed
issue_for "$link" device-20
expect_refusal 500 token_failed
sql "DROP TRIGGER smartcars_check_refuse_token"
expect_works "$newest"
expect_works "$link"
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE pilotID = 1 AND isLink = 0")" != 20 ]; then
    fail "a failed issue deleted device tokens"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Tokens WHERE tokenHash = '$oldest_hash'")" != 1 ]; then
    fail "a failed issue evicted the oldest device token"
fi

check "revoke answers 204 and the token is refused at the next request"
revoke "$newest"
expect_status 204
expect_empty_body
expect_refused "$newest"
expect_works "$link"
expect_nothing_secret_logged "$newest"

check "revoke of an unknown token answers 204"
revoke "$UNKNOWN_TOKEN"
expect_status 204

check "a token after revoke, mid-flight: flights/update refuses it at the next request"
flight_bid=$(book_flight 1 1)
flight_token=$(link_token_for 1)
request POST flights/update "$(update_body "$flight_bid")" "$flight_token"
expect_status 200
revoke "$flight_token"
request POST flights/update "$(update_body "$flight_bid")" "$flight_token"
expect_status 401
expect_json .message 'The session provided is not valid'

check "a token after a password change, mid-flight: flights/update refuses it at the next request"
flight_token=$(link_token_for 1)
issue_for "$flight_token" cockpit
cockpit=$(answered_token)
request POST flights/update "$(update_body "$flight_bid")" "$cockpit"
expect_status 200
sql "UPDATE phpvms_pilots SET password = MD5(CONCAT('newpassword', 'newsalt')), salt = 'newsalt' WHERE pilotid = 1"
request POST flights/update "$(update_body "$flight_bid")" "$cockpit"
expect_status 401
expect_json .message 'The session provided is not valid'
request POST flights/update "$(update_body "$flight_bid")" "$flight_token"
expect_status 401
restore_pilot 1

check "a password change ends every token of the pilot"
restore_pilot 1
link=$(link_token_for 1)
issue_for "$link" tablet
tablet=$(answered_token)
expect_works "$tablet"
second_link=$(link_token_for 7)
sql "UPDATE phpvms_pilots SET password = MD5(CONCAT('newpassword', 'newsalt')), salt = 'newsalt' WHERE pilotid = 1"
expect_refused "$link"
expect_refused "$tablet"
expect_works "$second_link"
issue_for "$link" tablet
expect_refusal 401 invalid_token
restore_pilot 1

check "a deleted pilot's token is refused"
restore_pilot 7
gone=$(link_token_for 7)
expect_works "$gone"
sql "UPDATE phpvms_pilots SET pilotid = 77 WHERE pilotid = 7"
expect_refused "$gone"
sql "UPDATE phpvms_pilots SET pilotid = 7 WHERE pilotid = 77"

check "a device token 91 days idle is refused and the housekeeping deletes it; the link token still works"
link=$(link_token_for 1)
issue_for "$link" idle
idle=$(answered_token)
issue_for "$link" never-used
never_used=$(answered_token)
sql "UPDATE smartCARS3_Tokens SET lastUsedAt = $((NOW - 91 * DAY)) WHERE tokenHash IN ('$(token_hash "$idle")', '$(token_hash "$link")')"
sql "UPDATE smartCARS3_Tokens SET createdAt = $((NOW - 91 * DAY)), lastUsedAt = NULL WHERE tokenHash = '$(token_hash "$never_used")'"
sql "UPDATE smartCARS3_Housekeeping SET ranAt = $NOW"
expect_refused "$idle"
expect_refused "$never_used"
if ! is_stored "$idle"; then
    fail "the idle token was deleted before the housekeeping was due"
fi
expect_works "$link"
run_housekeeping
expect_works "$link"
if is_stored "$idle" || is_stored "$never_used"; then
    fail "the housekeeping did not delete the idle device tokens"
fi
if ! is_stored "$link"; then
    fail "the housekeeping deleted the idle link token"
fi

check "a device token 89 days idle still works"
issue_for "$link" recent
recent=$(answered_token)
sql "UPDATE smartCARS3_Tokens SET lastUsedAt = $((NOW - 89 * DAY)) WHERE tokenHash = '$(token_hash "$recent")'"
expect_works "$recent"

check "the housekeeping runs at most once an hour, from a token check or an issue"
issue_for "$link" stale
stale=$(answered_token)
sql "UPDATE smartCARS3_Tokens SET lastUsedAt = $((NOW - 91 * DAY)) WHERE tokenHash = '$(token_hash "$stale")'"
sql "UPDATE smartCARS3_Housekeeping SET ranAt = $((NOW - 3000))"
issue_for "$link" fresh
if ! is_stored "$stale"; then
    fail "the housekeeping ran within the hour"
fi
sql "UPDATE smartCARS3_Housekeeping SET ranAt = $((NOW - 3700))"
issue_for "$link" fresh
if is_stored "$stale"; then
    fail "an issue did not run the housekeeping once the hour passed"
fi
if [ "$(sql "SELECT ranAt >= $NOW FROM smartCARS3_Housekeeping")" != 1 ]; then
    fail "the housekeeping run was not recorded"
fi

check "the last use is written once a day at most"
fresh=$(answered_token)
fresh_hash=$(token_hash "$fresh")
expect_works "$fresh"
if [ "$(sql "SELECT lastUsedAt >= $NOW FROM smartCARS3_Tokens WHERE tokenHash = '$fresh_hash'")" != 1 ]; then
    fail "the first use was not written"
fi
sql "UPDATE smartCARS3_Tokens SET lastUsedAt = $((NOW - 3600)) WHERE tokenHash = '$fresh_hash'"
expect_works "$fresh"
if [ "$(sql "SELECT lastUsedAt FROM smartCARS3_Tokens WHERE tokenHash = '$fresh_hash'")" != "$((NOW - 3600))" ]; then
    fail "the last use was written again within the day"
fi
sql "UPDATE smartCARS3_Tokens SET lastUsedAt = $((NOW - DAY - 10)) WHERE tokenHash = '$fresh_hash'"
expect_works "$fresh"
if [ "$(sql "SELECT lastUsedAt >= $NOW FROM smartCARS3_Tokens WHERE tokenHash = '$fresh_hash'")" != 1 ]; then
    fail "the last use was not written after a day"
fi

check "pilot/resume and pilot/verify with a token answer the same token as the session"
request POST pilot/resume "$(jq -nc --arg session "$fresh" '{session: $session}')"
expect_status 200
expect_json .dbID 1
expect_json .session "$fresh"
expect_json '.expiry | type' number
if [ "$(printf '%s' "$BODY" | jq ".expiry > $NOW")" != true ]; then
    fail "the expiry is not in the future: $BODY"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Sessions WHERE pilotID = 1 AND isHashed = 1 AND expiry > $((NOW + 6 * DAY))")" != 1 ]; then
    fail "resume with a token stored a new session"
fi
request POST pilot/verify "$(jq -nc --arg session "$fresh" '{session: $session}')"
expect_status 200
expect_json .dbID 1
expect_json .session "$fresh"
expect_json '.expiry | type' number
expect_nothing_secret_logged "$fresh"

check "pilot/resume and pilot/verify refuse a revoked token"
revoke "$fresh"
request POST pilot/resume "$(jq -nc --arg session "$fresh" '{session: $session}')"
expect_status 401
request POST pilot/verify "$(jq -nc --arg session "$fresh" '{session: $session}')"
expect_status 401

check "a pending, rejected or retired pilot is refused at the exchange and on token use"
restore_pilot 1
session=$(login 1 password)
link=$(link_token_for 1)
issue_for "$link" laptop
laptop=$(answered_token)
for state in "confirmed = 0:409:pilot_pending" "confirmed = 2:403:pilot_rejected" "retired = 1:403:pilot_suspended" "retired = 2:403:pilot_suspended"; do
    restore_pilot 1
    sql "UPDATE phpvms_pilots SET ${state%%:*} WHERE pilotid = 1"
    expected="${state#*:}"
    exchange_session "$session"
    expect_refusal "${expected%%:*}" "${expected#*:}"
    issue_for "$link" laptop
    expect_refusal "${expected%%:*}" "${expected#*:}"
    request GET pilot/statistics "" "$laptop"
    expect_refusal "${expected%%:*}" "${expected#*:}"
    request POST pilot/resume "$(jq -nc --arg session "$laptop" '{session: $session}')"
    expect_refusal "${expected%%:*}" "${expected#*:}"
    request POST pilot/verify "$(jq -nc --arg session "$laptop" '{session: $session}')"
    expect_status 401
done
restore_pilot 1
expect_works "$laptop"

check "a pending pilot's own session exchanges to a refusal, never a token"
pending_session=$(stored_session_for 2)
exchange_session "$pending_session"
expect_refusal 409 pilot_pending
if [ "$(token_rows 2)" != 0 ]; then
    fail "a token was stored for a pending pilot"
fi

check "a body outside the rules is refused: invalid_request"
long_device=$(head -c 65 /dev/zero | tr '\0' 'a')
long_key=$(head -c 256 /dev/zero | tr '\0' 'a')
for body in \
    "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey, pilotId: 1}')" \
    "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey, deviceId: 12}')" \
    "$(jq -nc --arg apiKey "$session" --arg deviceId "$long_device" '{apiKey: $apiKey, deviceId: $deviceId}')" \
    "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey, deviceId: ""}')" \
    "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey, deviceId: "a b"}')" \
    "$(jq -nc --arg apiKey "$long_key" '{apiKey: $apiKey}')" \
    "$(jq -nc --arg apiKey "$session" '{apiKey: ($apiKey + "\u0001")}')" \
    '{"apiKey":""}' \
    '{"apiKey":12345678901234567890123456789}' \
    '{"deviceId":"phone"}'; do
    exchange "$body"
    expect_refusal 400 invalid_request
    expect_json .message 'Invalid request'
done
for body in \
    "$(jq -nc --arg token "$link" '{token: $token, apiKey: "x"}')" \
    "$(jq -nc --arg token "$link" '{token: $token, deviceId: 12}')" \
    '{"token":"sct_short"}' \
    "$(jq -nc --arg session "$session" '{token: $session}')"; do
    issue "$body"
    expect_refusal 400 invalid_request
done
for body in \
    "$(jq -nc --arg token "$link" '{token: $token, deviceId: "phone"}')" \
    '{"token":"not-a-token"}' \
    '{"token":1}'; do
    signed smartcars/token/revoke revoke "$body"
    expect_refusal 400 invalid_request
done
expect_works "$link"

check "a deviceId of 64 characters and a null deviceId are accepted"
exchange "$(jq -nc --arg apiKey "$session" --arg deviceId "$(head -c 64 /dev/zero | tr '\0' 'b')" '{apiKey: $apiKey, deviceId: $deviceId}')"
expect_status 200
exchange "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey, deviceId: null}')"
expect_status 200

check "the token routes take only the signed body: a session or query naming another proof changes nothing"
body=$(jq -nc --arg token "$UNKNOWN_TOKEN" '{token: $token}')
sign_request token "$body"
request POST "smartcars/token?token=$link" "$body" "$link" "${SIGNED_HEADERS[@]}"
expect_refusal 401 invalid_token

check "the token routes are signed: an unsigned request is refused"
request POST smartcars/token "$(jq -nc --arg token "$link" '{token: $token}')"
expect_refusal 401 signature_refused
request POST smartcars/token/exchange "$(jq -nc --arg apiKey "$session" '{apiKey: $apiKey}')"
expect_refusal 401 signature_refused

check "a signature for another purpose is refused"
body=$(jq -nc --arg token "$link" '{token: $token}')
sign_request revoke "$body"
request POST smartcars/token "$body" "" "${SIGNED_HEADERS[@]}"
expect_refusal 401 signature_refused
expect_works "$link"

check "OPTIONS smartcars/token and GET / list smartcars-tokens"
request OPTIONS smartcars/token
expect_status 200
expect_header X-SmartCARS-Capability smartcars-tokens
request OPTIONS ''
if ! response_header X-SmartCARS-Capability | grep -qw smartcars-tokens; then
    fail "OPTIONS / does not list smartcars-tokens"
fi
request GET /
expect_json '.capabilities | index("smartcars-tokens") != null' true

check "tokens off: issuing refused, tokens refused everywhere, revoke still deletes, capability gone"
link=$(link_token_for 1)
issue_for "$link" desk
desk=$(answered_token)
issue_for "$link" bin
binned=$(answered_token)
set_module_config "'tokens' => false"
exchange_session "$session"
expect_refusal 403 tokens_disabled
expect_json .message 'smartCARS tokens are switched off at this VA'
issue_for "$link" desk
expect_refusal 403 tokens_disabled
issue '{"not":"valid"}'
expect_refusal 403 tokens_disabled
expect_refused "$desk"
request POST pilot/resume "$(jq -nc --arg session "$desk" '{session: $session}')"
expect_status 401
request POST pilot/verify "$(jq -nc --arg session "$desk" '{session: $session}')"
expect_status 401
expect_works "$session"
revoke "$binned"
expect_status 204
request OPTIONS smartcars/token
expect_header X-SmartCARS-Capability ''
request GET /
expect_json '.capabilities | index("smartcars-tokens")' null
if ! is_stored "$desk"; then
    fail "switching tokens off deleted a token"
fi

check "tokens on again: the kept tokens work again, a revoked one does not"
clear_module_config
expect_works "$desk"
expect_refused "$binned"
issue_for "$link" desk
expect_status 200

check "a tokens setting that is not a boolean reads as off"
set_module_config "'tokens' => 1"
exchange_session "$session"
expect_refusal 403 tokens_disabled
expect_refused "$desk"
set_module_config "'tokens' => 'yes'"
issue_for "$link" desk
expect_refusal 403 tokens_disabled
clear_module_config

check "a database failure answers 500 token_failed and logs no secret"
link=$(link_token_for 1)
sql "RENAME TABLE smartCARS3_Tokens TO smartCARS3_TokensAway"
exchange_session "$session"
expect_refusal 500 token_failed
expect_json .message 'The request failed, try again later'
expect_log "$FAILED_LOG"
expect_nothing_secret_logged "$session"
issue_for "$link" crash
expect_refusal 500 token_failed
expect_nothing_secret_logged "$link"
revoke "$link"
expect_refusal 500 token_failed
expect_nothing_secret_logged "$link"
request GET pilot/statistics "" "$link"
expect_status 500
expect_nothing_secret_logged "$link"
sql "RENAME TABLE smartCARS3_TokensAway TO smartCARS3_Tokens"
expect_works "$link"
