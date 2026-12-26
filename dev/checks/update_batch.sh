book() {
    sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES ($1, $2, NOW()); SELECT LAST_INSERT_ID();"
}

start_flight() {
    request POST flights/start "{\"bidID\":$1}" "$2"
    printf '%s' "$BODY" | jq -r '.trackingID'
}

update_body() {
    jq -nc --argjson extra "$1" '{timeRemaining: 0.5, latitude: 41.5, longitude: -72.0, heading: 45, altitude: 12000, groundSpeed: 300, distanceRemaining: 90, route: ["DCT"], phase: "cruise", network: "offline", aircraft: 1} + $extra'
}

# batch_entry TOKEN UPDATE_JSON
batch_entry() {
    jq -nc --arg token "$1" --argjson update "$2" '{token: $token, update: $update}'
}

# batch_body ENTRY_JSON...
batch_body() {
    printf '%s\n' "$@" | jq -sc '{updates: .}'
}

acars_row() {
    sql "SELECT CONCAT(flightnum, ' ', arricao, ' ', phasedetail, ' ', alt) FROM phpvms_acarsdata WHERE pilotid = $1"
}

positions() {
    sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = $1"
}

session=$(login 1 password)
other_session=$(login 7 password)
bid=$(book 1 1)
uuid=$(start_flight "$bid" "$session")
other_bid=$(book 7 2)
other_uuid=$(start_flight "$other_bid" "$other_session")

check "the capability list names flight-update-batch"
request GET /
expect_status 200
expect_json '.capabilities | index("flight-update-batch") != null' true
request OPTIONS flights/update/batch
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability flight-update-batch

check "a batch applies each pilot's update"
request POST flights/update/batch "$(batch_body \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "$other_session" "$(update_body "{\"bidID\":$other_bid,\"altitude\":15000}")")")"
expect_status 200
expect_json '.results | length' 2
expect_json '.results[0].status' 200
expect_json '.results[0].body | tojson' '{}'
expect_json '.results[1].status' 200
expect_json '.results[1].body | tojson' '{}'
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 12000" ] || fail "unexpected ACARS row of pilot 1: $(acars_row 1)"
[ "$(acars_row 7)" = "VMS200 KJFK Cruise 15000" ] || fail "unexpected ACARS row of pilot 7: $(acars_row 7)"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $bid AND uuid = '$uuid'")" = 1 ] || fail "pilot 1's position is not stored with the bid and the uuid"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 7 AND bidID = $other_bid")" = 1 ] || fail "pilot 7's position is not stored with the bid"

check "an entry with another pilot's token leaves that flight alone"
sleep 1
before_1=$(positions 1)
before_7=$(positions 7)
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
request POST flights/update/batch "$(batch_body \
    "$(batch_entry "$other_session" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\",\"altitude\":13000}")")")"
expect_status 200
expect_json '.results | length' 2
expect_json '.results[0].status' 404
expect_json '.results[0].body.code' no_active_flight
expect_json '.results[1].status' 200
[ "$(acars_row 7)" = "VMS200 KJFK Cruise 1" ] || fail "pilot 7's ACARS row changed: $(acars_row 7)"
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 13000" ] || fail "pilot 1's own entry was not applied: $(acars_row 1)"
[ "$(positions 7)" = "$before_7" ] || fail "a position was stored for pilot 7"
[ "$(positions 1)" = "$((before_1 + 1))" ] || fail "pilot 1 has $(positions 1) positions, expected $((before_1 + 1))"
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = open ] || fail "pilot 1's flight is no longer open"

check "a malformed entry does not stop the others"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
request POST flights/update/batch "$(batch_body \
    '"not an entry"' \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\",\"latitude\":\"north\"}")")" \
    "$(jq -nc --argjson update "$(update_body "{\"uuid\":\"$uuid\"}")" '{update: $update}')" \
    "$(batch_entry "not-a-session" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(jq -nc --arg token "$session" '{token: $token, update: "not an update"}')" \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\",\"groundSpeed\":-1}")")" \
    "$(batch_entry "$session" "$(update_body '{"uuid":"no-such-flight"}')")" \
    "$(batch_entry "$session" "$(update_body '{}')")" \
    "$(batch_entry "$other_session" "$(update_body "{\"uuid\":\"$other_uuid\",\"altitude\":16000}")")")"
expect_status 200
expect_json '.results | length' 9
expect_json '.results[0].status' 400
expect_json '.results[0].body.code' invalid_request
expect_json '.results[1].status' 400
expect_json '.results[1].body.code' invalid_request
expect_json '.results[1].body.message' 'Invalid type for latitude (expected `latitude` [Raw Type: `string`])'
expect_json '.results[2].status' 401
expect_json '.results[2].body.message' 'The session provided is not valid'
expect_json '.results[3].status' 401
expect_json '.results[4].status' 400
expect_json '.results[4].body.code' invalid_request
expect_json '.results[5].status' 400
expect_json '.results[5].body.message' 'Ground speed must be above 0'
expect_json '.results[6].status' 404
expect_json '.results[6].body.code' no_active_flight
expect_json '.results[7].status' 400
expect_json '.results[7].body.message' 'A uuid or a bidID is required'
expect_json '.results[8].status' 200
expect_json '.results[8].body | tojson' '{}'
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 1" ] || fail "pilot 1's ACARS row changed: $(acars_row 1)"
[ "$(acars_row 7)" = "VMS200 KJFK Cruise 16000" ] || fail "pilot 7's entry was not applied: $(acars_row 7)"

check "a refused pilot's entry answers the refusal"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
sql "UPDATE phpvms_pilots SET retired = 1 WHERE pilotid = 7"
request POST flights/update/batch "$(batch_body \
    "$(batch_entry "$other_session" "$(update_body "{\"uuid\":\"$other_uuid\"}")")" \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\",\"altitude\":14000}")")")"
expect_status 200
expect_json '.results[0].status' 403
expect_json '.results[0].body.code' pilot_suspended
expect_json '.results[0].body.message' 'This pilot account is suspended'
expect_json '.results[1].status' 200
sql "UPDATE phpvms_pilots SET retired = 0, confirmed = 0 WHERE pilotid = 7"
request POST flights/update/batch "$(batch_body "$(batch_entry "$other_session" "$(update_body "{\"uuid\":\"$other_uuid\"}")")")"
expect_status 200
expect_json '.results[0].status' 409
expect_json '.results[0].body.code' pilot_pending
sql "UPDATE phpvms_pilots SET confirmed = 1 WHERE pilotid = 7"
[ "$(acars_row 7)" = "VMS200 KJFK Cruise 1" ] || fail "the refused pilot's ACARS row changed: $(acars_row 7)"
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 14000" ] || fail "pilot 1's entry was not applied: $(acars_row 1)"

check "four invalid tokens refuse the whole batch and apply nothing"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
before_1=$(positions 1)
before_7=$(positions 7)
request POST flights/update/batch "$(batch_body \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\",\"altitude\":17000}")")" \
    "$(batch_entry "guess-1" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(jq -nc --argjson update "$(update_body "{\"uuid\":\"$uuid\"}")" '{update: $update}')" \
    "$(batch_entry "guess-3" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "guess-4" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "$other_session" "$(update_body "{\"uuid\":\"$other_uuid\",\"altitude\":17000}")")")"
expect_status 401
expect_json .code too_many_invalid_tokens
expect_json '.results' null
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 1" ] || fail "pilot 1's ACARS row changed: $(acars_row 1)"
[ "$(acars_row 7)" = "VMS200 KJFK Cruise 1" ] || fail "pilot 7's ACARS row changed: $(acars_row 7)"
[ "$(positions 1)" = "$before_1" ] || fail "a position was stored for pilot 1"
[ "$(positions 7)" = "$before_7" ] || fail "a position was stored for pilot 7"

check "three invalid tokens still apply the valid entries"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
sql "UPDATE phpvms_pilots SET retired = 1 WHERE pilotid = 7"
request POST flights/update/batch "$(batch_body \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\",\"altitude\":18000}")")" \
    "$(batch_entry "guess-1" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(jq -nc --argjson update "$(update_body "{\"uuid\":\"$uuid\"}")" '{update: $update}')" \
    "$(batch_entry "guess-3" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "$other_session" "$(update_body "{\"uuid\":\"$other_uuid\"}")")")"
sql "UPDATE phpvms_pilots SET retired = 0 WHERE pilotid = 7"
expect_status 200
expect_json '.results | length' 5
expect_json '.results[0].status' 200
expect_json '.results[1].status' 401
expect_json '.results[2].status' 401
expect_json '.results[3].status' 401
expect_json '.results[4].status' 403
expect_json '.results[4].body.code' pilot_suspended
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 18000" ] || fail "pilot 1's entry was not applied: $(acars_row 1)"
[ "$(acars_row 7)" = "VMS200 KJFK Cruise 1" ] || fail "the refused pilot's ACARS row changed: $(acars_row 7)"

check "more than 50 entries answer 422 invalid_request and apply nothing"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
before_1=$(positions 1)
entry=$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\"}")")
entries=()
for _ in $(seq 1 51); do
    entries+=("$entry")
done
request POST flights/update/batch "$(batch_body "${entries[@]}")"
expect_status 422
expect_json .code invalid_request
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 1" ] || fail "pilot 1's ACARS row changed: $(acars_row 1)"
[ "$(positions 1)" = "$before_1" ] || fail "a position was stored"
for body in '{}' '{"updates":[]}' '{"updates":{"a":1}}' '{"updates":"x"}' '[]' 'not json'; do
    request POST flights/update/batch "$body"
    if [ "$STATUS" != 422 ] || [ "$(printf '%s' "$BODY" | jq -r .code 2>/dev/null)" != invalid_request ]; then
        fail "$body answered $STATUS: $BODY"
    fi
done
request POST flights/update/batch "$(batch_body "${entries[@]:0:50}")"
expect_status 200
expect_json '.results | length' 50
request GET flights/update/batch
expect_status 405
expect_json .code invalid_request

check "the single flights/update answers as before"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"altitude\":11000}")" "$session"
expect_status 200
expect_empty_body
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 11000" ] || fail "unexpected ACARS row of pilot 1: $(acars_row 1)"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$other_session"
expect_status 404
expect_json .code no_active_flight
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"groundSpeed\":-1}")" "$session"
expect_status 400
expect_json .message 'Ground speed must be above 0'
expect_json .code invalid_request
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")"
expect_status 401
expect_json .message 'The session provided is not valid'
request GET flights/update "" "$session"
expect_status 405

check "an entry missing a field answers its own 400 with no PHP notice"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
request POST flights/update/batch "$(batch_body \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\"}" | jq -c 'del(.latitude)')")" \
    "$(batch_entry "$other_session" "$(update_body "{\"uuid\":\"$other_uuid\",\"altitude\":19000}")")")"
expect_status 200
expect_json '.results[0].status' 400
expect_json '.results[0].body.message' 'Invalid type for latitude (expected `latitude` [Raw Type: `NULL`])'
expect_json '.results[1].status' 200
expect_no_log 'Undefined index'
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 1" ] || fail "pilot 1's ACARS row changed: $(acars_row 1)"
[ "$(acars_row 7)" = "VMS200 KJFK Cruise 19000" ] || fail "pilot 7's entry was not applied: $(acars_row 7)"

check "updates sent as an object answer 422 invalid_request and apply nothing"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
before_1=$(positions 1)
request POST flights/update/batch "$(jq -nc --argjson entry "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\"}")")" '{updates: {"0": $entry}}')"
expect_status 422
expect_json .code invalid_request
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 1" ] || fail "pilot 1's ACARS row changed: $(acars_row 1)"
[ "$(positions 1)" = "$before_1" ] || fail "a position was stored"

check "an entry whose session cannot be checked answers 500 and is not counted as an invalid token"
sleep 1
sql "UPDATE phpvms_acarsdata SET alt = 1 WHERE pilotid IN (1, 7)"
sql "RENAME TABLE smartCARS3_Tokens TO smartCARS3_TokensAway"
request POST flights/update/batch "$(batch_body \
    "$(batch_entry "$session" "$(update_body "{\"uuid\":\"$uuid\",\"altitude\":20000}")")" \
    "$(batch_entry "guess-1" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "guess-2" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "guess-3" "$(update_body "{\"uuid\":\"$uuid\"}")")" \
    "$(batch_entry "sct_$(printf 'A%.0s' $(seq 1 43))" "$(update_body "{\"uuid\":\"$uuid\"}")")")"
sql "RENAME TABLE smartCARS3_TokensAway TO smartCARS3_Tokens"
expect_status 200
expect_json '[.results[].status] | map(tostring) | join(",")' '200,401,401,401,500'
expect_json '.results[4].body.message' 'The session could not be checked'
[ "$(acars_row 1)" = "VMS100 KBOS Cruise 20000" ] || fail "pilot 1's entry was not applied: $(acars_row 1)"
