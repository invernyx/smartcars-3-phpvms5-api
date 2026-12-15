base64url() {
    printf '%s' "$1" | base64 | tr -d '=\n' | tr '+/' '-_'
}

restore_pilot_1() {
    local row salt state
    row=$(grep -E "^ *\(1, 'Active'" /seed.sql)
    salt=$(printf '%s' "$row" | sed -nE "s/.*\)\), '([^']*)',.*/\1/p")
    state=$(printf '%s' "$row" | sed -nE "s/.*, ([0-9]+), ([0-9]+), NOW\(\).*/confirmed = \1, retired = \2/p")
    if [ -z "$salt" ] || [ -z "$state" ]; then
        echo "restore_pilot_1: pilot 1 not found in seed.sql" >&2
        exit 2
    fi
    sql "UPDATE phpvms_pilots SET salt = '$salt', $state WHERE pilotid = 1"
}

site_request() {
    MODULE_URL="${MODULE_URL%/api/*}" request "$@"
}

RAW_HEADER=$(base64url '{"typ":"JWT","alg":"HS256"}')

check "a forged token on a fresh install is refused and the module tables are created"
drop_module_tables
request GET pilot/statistics "" "x.$(base64url '{"sub":1,"exp":9999999999}').y"
expect_status 401
expect_json .message 'The session provided is not valid'
if [ "$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Sessions'")" != 1 ]; then
    fail "smartCARS3_Sessions does not exist after the first request"
fi

session_lookup_index() {
    sql "SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Sessions' AND INDEX_NAME = 'sessionLookup' AND COLUMN_NAME = 'sessionID' AND SEQ_IN_INDEX = 1"
}

check "every module table exists after the first request, at schema version 11"
if [ "$(sql "SELECT CHARACTER_MAXIMUM_LENGTH FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Sessions' AND COLUMN_NAME = 'sessionID'")" != 191 ]; then
    fail "a new smartCARS3_Sessions.sessionID is not varchar(191)"
fi
for table in Schema Sessions OngoingFlights FlightData BidAircraft LoginAttempts FiledFlights PirepData Flights FlightAnalyses Tokens SignedNonces RegistrationEvents Housekeeping AutoUpdate; do
    if [ "$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_$table'")" != 1 ]; then
        fail "smartCARS3_$table does not exist"
    fi
done
if [ "$(sql 'SELECT version FROM smartCARS3_Schema' 2>/dev/null)" != 11 ]; then
    fail "smartCARS3_Schema does not hold version 11"
fi
if [ "$(session_lookup_index)" != 1 ]; then
    fail "a new smartCARS3_Sessions has no sessionLookup index on sessionID"
fi

check "a 1.0.2 sessions table gains the new columns and keeps its rows"
drop_module_tables
sql "CREATE TABLE smartCARS3_Sessions (pilotID int(11) NOT NULL, sessionID varchar(256) NOT NULL, expiry int(11) NOT NULL, PRIMARY KEY(pilotID, sessionID)) DEFAULT CHARSET=latin1"
upgraded_session="$RAW_HEADER.$(base64url '{"sub":1,"exp":9999999990}').upgraded"
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry) VALUES (1, '$upgraded_session', 9999999990)"
request GET pilot/statistics "" "$upgraded_session"
expect_status 200
expect_json .pirepsFiled 1
if [ "$(sql "SELECT CONCAT(s.isHashed, ':', s.saltFingerprint = SHA2(CONCAT('smartcars-session|', p.password, '|', p.salt), 256)) FROM smartCARS3_Sessions s JOIN phpvms_pilots p ON p.pilotid = s.pilotID WHERE s.sessionID = '$upgraded_session'" 2>/dev/null)" != "0:1" ]; then
    fail "the 1.0.2 row was not kept with isHashed 0 and the pilot's salt fingerprint"
fi
if [ "$(sql "SELECT CHARACTER_MAXIMUM_LENGTH FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Sessions' AND COLUMN_NAME = 'sessionID'")" != 256 ]; then
    fail "an existing smartCARS3_Sessions.sessionID was resized"
fi
if [ "$(session_lookup_index)" != 1 ]; then
    fail "an existing smartCARS3_Sessions gained no sessionLookup index on sessionID"
fi

check "a password change ends a 1.0.x session"
upgraded_session_2="$RAW_HEADER.$(base64url '{"sub":7,"exp":9999999990}').upgradedtwo"
drop_module_tables
sql "CREATE TABLE smartCARS3_Sessions (pilotID int(11) NOT NULL, sessionID varchar(256) NOT NULL, expiry int(11) NOT NULL, PRIMARY KEY(pilotID, sessionID)) DEFAULT CHARSET=latin1"
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry) VALUES (7, '$upgraded_session_2', 9999999990)"
request GET pilot/statistics "" "$upgraded_session_2"
expect_status 200
sql "UPDATE phpvms_pilots SET password = MD5(CONCAT('changed', salt)) WHERE pilotid = 7"
request GET pilot/statistics "" "$upgraded_session_2"
expect_status 401
request POST pilot/resume "$(jq -nc --arg session "$upgraded_session_2" '{session: $session}')"
expect_status 401
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Sessions WHERE pilotID = 7 AND isHashed = 1")" != 0 ]; then
    fail "a session was issued from the ended 1.0.x session"
fi
reset_fixtures

check "resume renews a 1.0.x session into a hashed one that can be exchanged, and the raw one cannot be"
upgraded_session_3="$RAW_HEADER.$(base64url '{"sub":7,"exp":9999999980}').upgradedthree"
drop_module_tables
sql "CREATE TABLE smartCARS3_Sessions (pilotID int(11) NOT NULL, sessionID varchar(256) NOT NULL, expiry int(11) NOT NULL, PRIMARY KEY(pilotID, sessionID)) DEFAULT CHARSET=latin1"
upgraded_expiry=$(($(date +%s) + 3600))
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry) VALUES (7, '$upgraded_session_3', $upgraded_expiry)"
request POST pilot/resume "$(jq -nc --arg session "$upgraded_session_3" '{session: $session}')"
expect_status 200
expect_json .dbID 7
renewed=$(printf '%s' "$BODY" | jq -r '.session')
if [ "$renewed" = "$upgraded_session_3" ]; then
    fail "resume answered the 1.0.x session back"
fi
if [ "$(sql "SELECT isHashed FROM smartCARS3_Sessions WHERE sessionID = SHA2('$renewed', 256)")" != 1 ]; then
    fail "the renewed session has no hashed row"
fi
sign_request exchange "$(jq -nc --arg apiKey "$upgraded_session_3" '{apiKey: $apiKey}')"
request POST smartcars/token/exchange "$(jq -nc --arg apiKey "$upgraded_session_3" '{apiKey: $apiKey}')" "" "${SIGNED_HEADERS[@]}"
expect_status 401
expect_json .code invalid_token
sign_request exchange "$(jq -nc --arg apiKey "$renewed" '{apiKey: $apiKey}')"
request POST smartcars/token/exchange "$(jq -nc --arg apiKey "$renewed" '{apiKey: $apiKey}')" "" "${SIGNED_HEADERS[@]}"
expect_status 200

check "a request without an Authorization header is refused"
request GET pilot/statistics
expect_status 401
expect_json .message 'The session provided is not valid'

check "a Bearer header with no token is refused"
STATUS=$(curl -s -o /tmp/check-body -w '%{http_code}' -H 'Authorization: Bearer ' "$MODULE_URL/pilot/statistics")
BODY=$(cat /tmp/check-body)
expect_status 401
expect_json .message 'The session provided is not valid'

check "a two-part token is refused"
request GET pilot/statistics "" "x.$(base64url '{"sub":1,"exp":9999999999}')"
expect_status 401
expect_json .message 'The session provided is not valid'

check "a session from pilot/login works and is stored hashed"
session=$(login 1 password)
request GET pilot/statistics "" "$session"
expect_status 200
expect_json .pirepsFiled 1
stored=$(sql "SELECT CONCAT(isHashed, ':', sessionID) FROM smartCARS3_Sessions WHERE pilotID = 1 AND isHashed = 1" 2>/dev/null)
stored_id="${stored#1:}"
if [ "$stored" = "$stored_id" ] || [ "${#stored_id}" != 64 ]; then
    fail "expected one hashed row with a 64-char sessionID, got: $stored"
fi
if [ "$stored_id" = "$session" ]; then
    fail "the stored sessionID is the token itself"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Sessions WHERE sessionID = '$session'")" != 0 ]; then
    fail "the token is stored in clear"
fi

check "the stored hash of a session is not accepted as a token"
request GET pilot/statistics "" "$stored_id"
expect_status 401

check "pilot/verify and pilot/resume accept a hashed session, and resume issues a hashed one"
request POST pilot/verify "$(jq -nc --arg session "$session" '{session: $session}')"
expect_status 200
expect_json .dbID 1
request POST pilot/resume "$(jq -nc --arg session "$session" '{session: $session}')"
expect_status 200
expect_json .dbID 1
resumed=$(printf '%s' "$BODY" | jq -r '.session')
if [ "$resumed" = "$session" ]; then
    fail "resume answered the session it was sent"
fi
if [ "$(sql "SELECT isHashed FROM smartCARS3_Sessions WHERE sessionID = SHA2('$resumed', 256)")" != 1 ]; then
    fail "the resumed session has no hashed row"
fi
request GET pilot/statistics "" "$resumed"
expect_status 200
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Sessions WHERE sessionID = '$resumed'")" != 0 ]; then
    fail "the resumed token is stored in clear"
fi

check "a raw 1.0.2 session row works until it expires"
raw_session="$RAW_HEADER.$(base64url '{"sub":7,"exp":9999999999}').rawsignature"
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry, saltFingerprint) SELECT pilotid, '$raw_session', 9999999999, SHA2(CONCAT('smartcars-session|', password, '|', salt), 256) FROM phpvms_pilots WHERE pilotid = 7"
request GET pilot/statistics "" "$raw_session"
expect_status 200
expect_json .pirepsFiled 0
request POST pilot/verify "$(jq -nc --arg session "$raw_session" '{session: $session}')"
expect_status 200
expect_json .dbID 7
sql "UPDATE smartCARS3_Sessions SET expiry = 1 WHERE sessionID = '$raw_session'"
request GET pilot/statistics "" "$raw_session"
expect_status 401

check "a raw session row without a salt fingerprint is refused"
unbound_session="$RAW_HEADER.$(base64url '{"sub":7,"exp":9999999999}').unbound"
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry) VALUES (7, '$unbound_session', 9999999999)"
request GET pilot/statistics "" "$unbound_session"
expect_status 401
hashed_before=$(sql "SELECT COUNT(*) FROM smartCARS3_Sessions WHERE pilotID = 7 AND isHashed = 1")
request POST pilot/resume "$(jq -nc --arg session "$unbound_session" '{session: $session}')"
expect_status 401
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_Sessions WHERE pilotID = 7 AND isHashed = 1")" != "$hashed_before" ]; then
    fail "a session was issued from the unbound raw row"
fi

check "the pilot comes from the session row, not from the token payload"
forged_session="$RAW_HEADER.$(base64url '{"sub":1,"exp":9999999999}').forged"
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry, saltFingerprint) SELECT pilotid, '$forged_session', 9999999999, SHA2(CONCAT('smartcars-session|', password, '|', salt), 256) FROM phpvms_pilots WHERE pilotid = 7"
request GET pilot/statistics "" "$forged_session"
expect_status 200
expect_json .pirepsFiled 0

check "a suspended pilot's session is refused, a pilot on leave keeps it"
restore_pilot_1
sql "UPDATE phpvms_pilots SET retired = 2 WHERE pilotid = 1"
request GET pilot/statistics "" "$session"
expect_status 403
expect_json .code pilot_suspended
expect_json .message 'This pilot account is suspended'
sql "UPDATE phpvms_pilots SET retired = 3 WHERE pilotid = 1"
request GET pilot/statistics "" "$session"
expect_status 200
sql "UPDATE phpvms_pilots SET retired = 9 WHERE pilotid = 1"
request GET pilot/statistics "" "$session"
expect_status 403
expect_json .code pilot_suspended

check "a pending or rejected pilot's session is refused"
restore_pilot_1
sql "UPDATE phpvms_pilots SET confirmed = 0 WHERE pilotid = 1"
request GET pilot/statistics "" "$session"
expect_status 409
expect_json .code pilot_pending
sql "UPDATE phpvms_pilots SET confirmed = 2 WHERE pilotid = 1"
request GET pilot/statistics "" "$session"
expect_status 403
expect_json .code pilot_rejected
restore_pilot_1
request GET pilot/statistics "" "$session"
expect_status 200

check "a hashed session ends when the pilot's salt changes"
restore_pilot_1
sql "UPDATE phpvms_pilots SET salt = 'changed' WHERE pilotid = 1"
request GET pilot/statistics "" "$session"
expect_status 401
expect_json .message 'The session provided is not valid'

check "a path outside the route list answers 404"
restore_pilot_1
request GET flights/../pilot/statistics "" "$session"
expect_status 404
expect_json .message 'The handler provided could not be found'
request GET nope/nothing "" "$session"
expect_status 404
expect_json .message 'The handler provided could not be found'
request GET pilot/statistics/extra "" "$session"
expect_status 404
expect_json .message 'The handler provided could not be found'
request GET assets/module "" "$session"
expect_status 404
expect_json .message 'The handler provided could not be found'

check "an unknown route answers 404 before phpVMS connects to the database"
count_unknown_route_connections() {
    local before after
    before=$(sql "SHOW GLOBAL STATUS LIKE 'Connections'" | awk '{print $2}')
    request GET nope/nothing
    after=$(sql "SHOW GLOBAL STATUS LIKE 'Connections'" | awk '{print $2}')
    connections_opened=$((after - before - 1))
}
# The counter is server-wide, so another client connecting at the same moment adds one: one retry.
count_unknown_route_connections
if [ "$connections_opened" != 0 ]; then
    count_unknown_route_connections
fi
expect_status 404
expect_json .message 'The handler provided could not be found'
[ "$connections_opened" = 0 ] || fail "the request opened $connections_opened database connections"
request OPTIONS nope/nothing
expect_status 200
expect_empty_body

check "a handler name that is not plain answers 404"
site_request GET api/php.vms5/pilot/statistics "" "$session"
expect_status 404
expect_json .message 'The handler provided could not be found'
site_request GET api/nothere
expect_status 404
expect_json .message 'The handler provided could not be found'

check "a version that is not a version number is ignored"
request GET "pilot/statistics?v=../../x" "" "$session"
expect_status 200
expect_json .pirepsFiled 1
request GET "/?v=../../x"
expect_status 200
expect_json .apiVersion 2.2.0

check "the sign-in routes are open whatever their case"
request GET pilot/Resume
expect_status 405
expect_json .message 'POST request method expected, received a GET request instead.'
request GET PILOT/VERIFY
expect_status 405
request GET pilot/LOGIN
expect_status 405

check "the version folder and the config file are not served"
site_request GET 2.2.0/handlers/phpvms5/assets/module.php
expect_status 403
site_request GET 2.2.0/handlers/phpvms5/pilot/statistics.php
expect_status 403
site_request GET smartcars-config.php
expect_status 403

check "a database error while checking the session answers 500, not 401"
session=$(login 1 password)
sql "ALTER TABLE smartCARS3_Sessions DROP COLUMN saltFingerprint"
request GET pilot/statistics "" "$session"
expect_status 500
expect_json .message 'The session could not be checked'
request POST pilot/resume "$(jq -nc --arg session "$session" '{session: $session}')"
expect_status 500
expect_json .message 'The session could not be checked'
sql "DROP TABLE smartCARS3_Schema"
