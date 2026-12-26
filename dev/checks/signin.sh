signin_base64url() {
    printf '%s' "$1" | base64 | tr -d '=\n' | tr '+/' '-_'
}

login_request() {
    request POST "pilot/login?username=$1" "$(jq -nc --arg password "$2" '{password: $password}')"
}

session_request() {
    request POST "pilot/$1" "$(jq -nc --arg session "$2" '{session: $session}')"
}

session_rows() {
    sql "SELECT COUNT(*) FROM smartCARS3_Sessions WHERE pilotID = $1"
}

failure_count() {
    sql "SELECT IFNULL(SUM(failures), 0) FROM smartCARS3_LoginAttempts WHERE pilotID = $1"
}

SIGNIN_HEADER=$(signin_base64url '{"typ":"JWT","alg":"HS256"}')

check "pilot/login answers a three-part session and its expiry"
login_request 1 password
expect_status 200
expect_json .dbID 1
expect_json '.session | split(".") | length' 3
expect_json '.expiry > now' true
expect_json 'has("password") or has("salt")' false

check "pilot/login accepts the pilot's email address"
login_request active@example.com password
expect_status 200
expect_json .dbID 1

check "pilot/login refuses a pilot who may not fly and stores no session"
login_request 2 password
expect_status 409
expect_json .code pilot_pending
expect_json .message 'This pilot account is waiting for approval'
login_request 3 password
expect_status 403
expect_json .code pilot_rejected
expect_json .message 'This pilot account was rejected'
login_request 4 password
expect_status 403
expect_json .code pilot_suspended
expect_json .message 'This pilot account is suspended'
login_request 5 password
expect_status 403
expect_json .code pilot_suspended
for pilot in 2 3 4 5; do
    if [ "$(session_rows $pilot)" != 0 ]; then
        fail "pilot $pilot was given a session"
    fi
done

check "pilot/login lets a pilot on leave in"
login_request 6 password
expect_status 200
expect_json .dbID 6

check "pilot/login checks the password before the pilot's state"
login_request 2 wrong
expect_status 401
expect_json 'has("code")' false

check "an unknown user and a wrong password get the same answer"
login_request 999 password
expect_status 401
unknown_body="$BODY"
login_request nobody@example.com password
expect_status 401
if [ "$BODY" != "$unknown_body" ]; then
    fail "an unknown email answers $BODY, an unknown id $unknown_body"
fi
login_request 6 wrong
expect_status 401
if [ "$BODY" != "$unknown_body" ]; then
    fail "a wrong password answers $BODY, an unknown user $unknown_body"
fi
expect_json .message 'The username or password was not correct'

check "an unknown user is not counted as a failed sign-in"
if [ "$(sql 'SELECT COUNT(*) FROM smartCARS3_LoginAttempts WHERE pilotID = 999')" != 0 ]; then
    fail "an unknown user has a failed sign-in row"
fi

check "a wrong password is counted and a successful sign-in clears the count"
login_request 1 wrong
expect_status 401
if [ "$(failure_count 1)" != 1 ]; then
    fail "expected 1 failed sign-in for pilot 1, got $(failure_count 1)"
fi
login_request 1 password
expect_status 200
if [ "$(failure_count 1)" != 0 ]; then
    fail "pilot 1 still has $(failure_count 1) failed sign-ins after signing in"
fi

check "10 failed sign-ins in a minute refuse the right password with 429"
for _ in $(seq 1 10); do
    login_request 7 wrong
    if [ "$STATUS" != 401 ]; then
        fail "a wrong password answered $STATUS: $BODY"
    fi
done
login_request 7 password
expect_status 429
expect_json .code too_many_attempts
expect_json .message 'Too many sign-in attempts, try again in a minute'
login_request 7 wrong
expect_status 429
if [ "$(failure_count 7)" != 10 ]; then
    fail "refused attempts were counted: $(failure_count 7) failures"
fi

check "the limit is per pilot"
login_request 1 password
expect_status 200

check "the limit ends a minute after the window started and the count is cleared"
sql "UPDATE smartCARS3_LoginAttempts SET windowStart = windowStart - 61"
login_request 7 password
expect_status 200
expect_json .dbID 7
if [ "$(failure_count 7)" != 0 ]; then
    fail "the failed sign-ins were not cleared: $(failure_count 7)"
fi

check "a failed sign-in after the window starts a new one"
sql "INSERT INTO smartCARS3_LoginAttempts (pilotID, windowStart, failures) VALUES (7, UNIX_TIMESTAMP() - 120, 10) ON DUPLICATE KEY UPDATE windowStart = UNIX_TIMESTAMP() - 120, failures = 10"
login_request 7 wrong
expect_status 401
if [ "$(failure_count 7)" != 1 ]; then
    fail "expected 1 failure in the new window, got $(failure_count 7)"
fi

check "parallel wrong passwords never pass the limit"
sql "INSERT INTO smartCARS3_LoginAttempts (pilotID, windowStart, failures) VALUES (6, UNIX_TIMESTAMP(), 9) ON DUPLICATE KEY UPDATE windowStart = UNIX_TIMESTAMP(), failures = 9"
# Holding the table queues every request at its first statement on it, so they all go on together.
"${MYSQL[@]}" -N -B -e "LOCK TABLES smartCARS3_LoginAttempts WRITE; SELECT SLEEP(30); UNLOCK TABLES;" > /dev/null 2>&1 &
table_holder=$!
table_holder_id=
if wait_for_sql "SELECT COUNT(*) = 1 FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP(30)%'" "the helper never locked smartCARS3_LoginAttempts"; then
    table_holder_id=$(sql "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP(30)%'")
fi
burst_dir=$(mktemp -d)
for attempt in $(seq 1 12); do
    curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' --data '{"password":"wrong"}' \
        "$MODULE_URL/pilot/login?username=6" > "$burst_dir/$attempt" &
done
wait_for_sql "SELECT COUNT(*) >= 12 FROM information_schema.PROCESSLIST WHERE STATE LIKE 'Waiting for table%' AND INFO LIKE '%smartCARS3_LoginAttempts%'" "not every sign-in waited on the locked table" 100
# KILL QUERY ends the SLEEP, so the holder's UNLOCK TABLES lets the queued requests go on together.
[ -n "$table_holder_id" ] && sql "KILL QUERY $table_holder_id"
wait
wrong_answers=$(cat "$burst_dir"/* | grep -c '^401$')
limited_answers=$(cat "$burst_dir"/* | grep -c '^429$')
rm -rf "$burst_dir"
if [ "$wrong_answers" != 1 ] || [ $((wrong_answers + limited_answers)) != 12 ]; then
    fail "with 9 failures on record, $wrong_answers of 12 parallel attempts were let through and $limited_answers refused"
fi
login_request 6 password
expect_status 429
sql "DELETE FROM smartCARS3_LoginAttempts WHERE pilotID = 6"

check "pilot/login and pilot/resume refuse a missing or malformed value with invalid_request"
request POST 'pilot/login' '{"password":"password"}'
expect_status 400
expect_json .code invalid_request
expect_json .message 'Username is a required parameter (type `string`)'
request POST 'pilot/login?username=1' '{}'
expect_status 400
expect_json .code invalid_request
expect_json .message 'Password is a required field (type `string`)'
request POST pilot/resume '{}'
expect_status 400
expect_json .code invalid_request
expect_json .message 'Session is a required field (type `string`)'
request POST pilot/resume '{"session":"not-a-jwt"}'
expect_status 400
expect_json .code invalid_request
expect_json .message 'The session provided was not in valid JWT format'

check "pilot/resume answers a new session and the old one works until it expires"
session=$(login 1 password)
session_request resume "$session"
expect_status 200
expect_json .dbID 1
expect_json '.session | split(".") | length' 3
resumed=$(printf '%s' "$BODY" | jq -r '.session')
if [ "$resumed" = "$session" ]; then
    fail "resume answered the same session"
fi
request GET pilot/statistics "" "$resumed"
expect_status 200
request GET pilot/statistics "" "$session"
expect_status 200
sql "UPDATE smartCARS3_Sessions SET expiry = 1 WHERE sessionID = SHA2('$session', 256)"
request GET pilot/statistics "" "$session"
expect_status 401

check "pilot/resume of a bound raw 1.0.2 session row stores the new session hashed"
raw_session="$SIGNIN_HEADER.$(signin_base64url '{"sub":7,"exp":9999999999}').rawsignature"
raw_expiry=$(($(date +%s) + 3600))
sql "INSERT INTO smartCARS3_Sessions (pilotID, sessionID, expiry, saltFingerprint) SELECT pilotid, '$raw_session', $raw_expiry, SHA2(CONCAT('smartcars-session|', password, '|', salt), 256) FROM phpvms_pilots WHERE pilotid = 7"
session_request resume "$raw_session"
expect_status 200
expect_json .dbID 7
resumed=$(printf '%s' "$BODY" | jq -r '.session')
if [ "$resumed" = "$raw_session" ]; then
    fail "resume answered the raw session back"
fi
if [ "$(sql "SELECT isHashed FROM smartCARS3_Sessions WHERE sessionID = SHA2('$resumed', 256)")" != 1 ]; then
    fail "the resumed session has no hashed row"
fi

check "pilot/resume refuses an unknown session"
session_request resume "$SIGNIN_HEADER.$(signin_base64url '{"sub":1,"exp":9999999999}').unknown"
expect_status 401

check "pilot/resume refuses a suspended pilot and issues no session"
session=$(login 1 password)
rows_before=$(session_rows 1)
sql "UPDATE phpvms_pilots SET retired = 2 WHERE pilotid = 1"
session_request resume "$session"
expect_status 403
expect_json .code pilot_suspended
expect_json .message 'This pilot account is suspended'
if [ "$(session_rows 1)" != "$rows_before" ]; then
    fail "a session was issued to the suspended pilot"
fi
sql "UPDATE phpvms_pilots SET retired = 0 WHERE pilotid = 1"

check "pilot/verify answers the profile with the session it was sent"
login_request 1 password
session=$(printf '%s' "$BODY" | jq -r '.session')
expiry=$(printf '%s' "$BODY" | jq -r '.expiry')
session_request verify "$session"
expect_status 200
expect_json .dbID 1
expect_json .pilotID VMS0001
expect_json .firstName Active
expect_json .rank 'New Hire'
expect_json .session "$session"
expect_json .expiry "$expiry"
expect_json 'has("password") or has("salt")' false

check "pilot/verify answers an empty 401 for a session it cannot accept"
session_request verify "$SIGNIN_HEADER.$(signin_base64url '{"sub":1,"exp":9999999999}').unknown"
expect_status 401
expect_empty_body
session_request verify abc
expect_status 401
expect_empty_body
request POST pilot/verify '{}'
expect_status 401
expect_empty_body
expired=$(login 7 password)
sql "UPDATE smartCARS3_Sessions SET expiry = UNIX_TIMESTAMP() - 1 WHERE sessionID = SHA2('$expired', 256)"
session_request verify "$expired"
expect_status 401
expect_empty_body

check "pilot/verify answers an empty 401 for a pilot who may not fly"
sql "UPDATE phpvms_pilots SET retired = 2 WHERE pilotid = 1"
session_request verify "$session"
expect_status 401
expect_empty_body
sql "UPDATE phpvms_pilots SET retired = 0, confirmed = 0 WHERE pilotid = 1"
session_request verify "$session"
expect_status 401
expect_empty_body
sql "UPDATE phpvms_pilots SET confirmed = 1 WHERE pilotid = 1"
