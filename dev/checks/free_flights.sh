placeholder_counts() {
    sql "SELECT (SELECT COUNT(*) FROM phpvms_airports WHERE icao = 'XXXX'), (SELECT COUNT(*) FROM phpvms_aircraft WHERE registration = 'SC-FREE')"
}

free_start() {
    request POST flights/free/start "$1" "$2"
}

check "flights/free/start answers 422 free_flights_disabled and creates no placeholder while freeFlights is off"
session=$(login 1 password)
free_start '{"flightNumber":"VMS900","departure":"KJFK","arrival":"KBOS"}' "$session"
expect_status 422
expect_json '.code' free_flights_disabled
[ "$(placeholder_counts)" = "$(printf '0\t0')" ] || fail "placeholder rows exist: $(placeholder_counts)"
[ "$(sql 'SELECT COUNT(*) FROM smartCARS3_Flights')" = 0 ] || fail "a flight row was written"

check "flights/free/start writes an open free flight row and creates the placeholders"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
free_start '{"flightNumber":"VMS901","departure":"KJFK","arrival":"KBOS","aircraftID":1,"route":["GREKI","JUDDS"],"cruise":35000}' "$session"
expect_status 200
tracking_id=$(printf '%s' "$BODY" | jq -r '.trackingID')
if ! printf '%s' "$tracking_id" | grep -Eq '^[0-9a-zA-Z]{12}$'; then
    fail "trackingID is not 12 alphanumeric characters: $tracking_id"
fi
row=$(sql "SELECT pilotID, bidID IS NULL, kind, state, code IS NULL, flightnum, depicao, arricao, aircraftID, route, cruise FROM smartCARS3_Flights WHERE uuid = '$tracking_id'")
[ "$row" = "$(printf '1\t1\tfree\topen\t1\tVMS901\tKJFK\tKBOS\t1\tGREKI JUDDS\t35000')" ] || fail "unexpected flight row: $row"
[ "$(placeholder_counts)" = "$(printf '1\t1')" ] || fail "placeholder rows: $(placeholder_counts)"
airport=$(sql "SELECT name, lat, lng, chartlink FROM phpvms_airports WHERE icao = 'XXXX'")
[ "$airport" = "$(printf 'Unknown / off-field\t0\t0\t')" ] || fail "unexpected placeholder airport: $airport"
aircraft=$(sql "SELECT fullname, name, icao, enabled, ranklevel FROM phpvms_aircraft WHERE registration = 'SC-FREE'")
[ "$aircraft" = "$(printf 'Unknown aircraft\tZZZZ\tZZZZ\t0\t0')" ] || fail "unexpected placeholder aircraft: $aircraft"

check "flights/free/start takes XXXX as the departure, and XXXX and the placeholder aircraft when arrival and aircraftID are left out"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
free_start '{"flightNumber":"FREE1","departure":"XXXX"}' "$session"
expect_status 200
tracking_id=$(printf '%s' "$BODY" | jq -r '.trackingID')
placeholder_id=$(sql "SELECT id FROM phpvms_aircraft WHERE registration = 'SC-FREE'")
row=$(sql "SELECT depicao, arricao, aircraftID, route IS NULL, cruise IS NULL FROM smartCARS3_Flights WHERE uuid = '$tracking_id'")
[ "$row" = "$(printf 'XXXX\tXXXX\t%s\t1\t1' "$placeholder_id")" ] || fail "unexpected flight row: $row"

check "flights/free/start refuses an unknown or 5-character departure or arrival"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
sql "INSERT INTO phpvms_airports (icao, name, country, lat, lng, hub, fuelprice, chartlink) VALUES ('KLONG', 'Long ident', '', 1, 1, 0, 0, '')"
for departure in ZZZZ KLONG; do
    free_start "{\"flightNumber\":\"VMS902\",\"departure\":\"$departure\",\"arrival\":\"KBOS\"}" "$session"
    expect_status 422
    expect_json '.code' unknown_departure_airport
done
for arrival in ZZZZ KLONG; do
    free_start "{\"flightNumber\":\"VMS902\",\"departure\":\"KJFK\",\"arrival\":\"$arrival\"}" "$session"
    expect_status 422
    expect_json '.code' unknown_arrival_airport
done
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_Flights WHERE flightnum = 'VMS902'")" = 0 ] || fail "a refused start wrote a flight row"

check "flights/free/start answers 409 aircraft_not_available for an unknown or disabled aircraft"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
for aircraft in 999 2; do
    free_start "{\"flightNumber\":\"VMS903\",\"departure\":\"KJFK\",\"arrival\":\"KBOS\",\"aircraftID\":$aircraft}" "$session"
    expect_status 409
    expect_json '.code' aircraft_not_available
done

check "flights/free/start answers 409 aircraft_not_allowed for an aircraft above the pilot's rank under RESTRICT_AIRCRAFT_RANKS"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
set_config RESTRICT_AIRCRAFT_RANKS true
free_start '{"flightNumber":"VMS904","departure":"KJFK","arrival":"KBOS","aircraftID":3}' "$session"
expect_status 409
expect_json '.code' aircraft_not_allowed
set_config RESTRICT_AIRCRAFT_RANKS false
free_start '{"flightNumber":"VMS904","departure":"KJFK","arrival":"KBOS","aircraftID":3}' "$session"
expect_status 200

check "flights/free/start answers 422 invalid_request for a bad flight number, departure, aircraft, route or cruise"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
for body in \
    '{"flightNumber":"VMS12345678","departure":"KJFK"}' \
    '{"flightNumber":"   ","departure":"KJFK"}' \
    '{"departure":"KJFK"}' \
    '{"flightNumber":"VMS905"}' \
    '{"flightNumber":"VMS905","departure":""}' \
    '{"flightNumber":"VMS905","departure":"KJFK","arrival":7}' \
    '{"flightNumber":"VMS905","departure":"KJFK","aircraftID":"one"}' \
    '{"flightNumber":"VMS905","departure":"KJFK","route":"GREKI JUDDS"}' \
    '{"flightNumber":"VMS905","departure":"KJFK","route":{"a":"GREKI"}}' \
    '{"flightNumber":"VMS905","departure":"KJFK","cruise":"high"}'; do
    free_start "$body" "$session"
    if [ "$STATUS" != 422 ] || [ "$(printf '%s' "$BODY" | jq -r '.code' 2>/dev/null)" != invalid_request ]; then
        fail "$body answered $STATUS: $BODY"
    fi
done
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_Flights WHERE flightnum LIKE 'VMS905%' OR flightnum = ''")" = 0 ] || fail "a refused start wrote a flight row"

check "A repeated free flight start within 10 minutes answers the open flight's tracking id"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
free_start '{"flightNumber":"VMS906","departure":"KJFK","arrival":"KBOS","aircraftID":1}' "$session"
expect_status 200
first_id=$(printf '%s' "$BODY" | jq -r '.trackingID')
free_start '{"flightNumber":"VMS906","departure":"KJFK","arrival":"KBOS","aircraftID":1}' "$session"
expect_status 200
expect_json '.trackingID' "$first_id"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_Flights WHERE flightnum = 'VMS906'")" = 1 ] || fail "the repeated start wrote a second row"
free_start '{"flightNumber":"VMS906","departure":"KJFK","arrival":"KPHL","aircraftID":1}' "$session"
expect_status 200
[ "$(printf '%s' "$BODY" | jq -r '.trackingID')" != "$first_id" ] || fail "a start to another arrival answered the same tracking id"
other_session=$(login 7 password)
free_start '{"flightNumber":"VMS906","departure":"KJFK","arrival":"KBOS","aircraftID":1}' "$other_session"
expect_status 200
[ "$(printf '%s' "$BODY" | jq -r '.trackingID')" != "$first_id" ] || fail "another pilot's start answered the same tracking id"
sql "UPDATE smartCARS3_Flights SET createdAt = createdAt - 601 WHERE uuid = '$first_id'"
free_start '{"flightNumber":"VMS906","departure":"KJFK","arrival":"KBOS","aircraftID":1}' "$session"
expect_status 200
[ "$(printf '%s' "$BODY" | jq -r '.trackingID')" != "$first_id" ] || fail "a start after 10 minutes answered the old tracking id"

check "A repeated free flight start does not answer a filed or cancelled flight"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
free_start '{"flightNumber":"VMS907","departure":"KJFK","arrival":"KBOS"}' "$session"
first_id=$(printf '%s' "$BODY" | jq -r '.trackingID')
sql "UPDATE smartCARS3_Flights SET state = 'filed' WHERE uuid = '$first_id'"
free_start '{"flightNumber":"VMS907","departure":"KJFK","arrival":"KBOS"}' "$session"
expect_status 200
[ "$(printf '%s' "$BODY" | jq -r '.trackingID')" != "$first_id" ] || fail "a start answered a filed flight's tracking id"

check "flights/free/start answers 503 start_in_progress while the pilot's start lock is held"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
lock_name="smartcars_$(sql "SELECT LEFT(MD5(DATABASE()), 8)")_free_start_1"
"${MYSQL[@]}" -N -B -e "SELECT GET_LOCK('$lock_name', 5); SELECT SLEEP(15);" >/dev/null &
locker=$!
sleep 1
free_start '{"flightNumber":"VMS908","departure":"KJFK","arrival":"KBOS"}' "$session"
expect_status 503
expect_json '.code' start_in_progress
wait "$locker"

check "A free flight start restores the placeholders after they were deleted"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
free_start '{"flightNumber":"VMS909","departure":"KJFK","arrival":"KBOS"}' "$session"
expect_status 200
sql "DELETE FROM phpvms_airports WHERE icao = 'XXXX'; DELETE FROM phpvms_aircraft WHERE registration = 'SC-FREE'"
free_start '{"flightNumber":"VMS910","departure":"XXXX"}' "$session"
expect_status 200
[ "$(placeholder_counts)" = "$(printf '1\t1')" ] || fail "placeholder rows after the restore: $(placeholder_counts)"

check "data/airports and data/aircraft leave the placeholders out"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
free_start '{"flightNumber":"VMS911","departure":"KJFK"}' "$session"
expect_status 200
sql "UPDATE phpvms_aircraft SET enabled = 1 WHERE registration = 'SC-FREE'"
request GET data/airports "" "$session"
expect_status 200
expect_json '[.[] | select(.code == "XXXX")] | length' 0
expect_json '[.[] | select(.code == "KJFK")] | length' 1
request GET data/aircraft "" "$session"
expect_status 200
expect_json '[.[] | select(.registration == "SC-FREE")] | length' 0
expect_json '[.[] | select((.id | tostring) == "1")] | length' 1

check "flights/free/start answers 503 start_in_progress while the placeholder lock is held"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
sql "DELETE FROM phpvms_aircraft WHERE registration = 'SC-FREE'"
lock_name="smartcars_$(sql "SELECT LEFT(MD5(DATABASE()), 8)")_free_placeholders"
"${MYSQL[@]}" -N -B -e "SELECT GET_LOCK('$lock_name', 5); SELECT SLEEP(15);" >/dev/null &
locker=$!
sleep 1
free_start '{"flightNumber":"VMS912","departure":"KJFK"}' "$session"
expect_status 503
expect_json '.code' start_in_progress
wait "$locker"

check "flights/free/start stores cruise only when it is a positive MySQL INT"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
for cruise in 0 -5 3000000000 '"99999999999999999999"' '"35000"'; do
    free_start "{\"flightNumber\":\"C$RANDOM\",\"departure\":\"KJFK\",\"cruise\":$cruise}" "$session"
    expect_status 200
    stored=$(sql "SELECT IFNULL(cruise, 'NULL') FROM smartCARS3_Flights WHERE uuid = '$(printf '%s' "$BODY" | jq -r '.trackingID')'")
    case "$cruise" in '"35000"') expected=35000 ;; *) expected=NULL ;; esac
    [ "$stored" = "$expected" ] || fail "cruise $cruise stored $stored, expected $expected"
done

check "flights/free/start takes the placeholder's aircraftID like a missing one, an empty arrival as XXXX and an empty route as NULL"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
set_config RESTRICT_AIRCRAFT_RANKS true
free_start '{"flightNumber":"VMS913","departure":"KJFK"}' "$session"
expect_status 200
placeholder_id=$(sql "SELECT id FROM phpvms_aircraft WHERE registration = 'SC-FREE'")
sql "UPDATE phpvms_aircraft SET ranklevel = 99 WHERE registration = 'SC-FREE'"
free_start "{\"flightNumber\":\"VMS914\",\"departure\":\"KJFK\",\"arrival\":\"\",\"aircraftID\":$placeholder_id,\"route\":[]}" "$session"
expect_status 200
row=$(sql "SELECT arricao, aircraftID, route IS NULL FROM smartCARS3_Flights WHERE uuid = '$(printf '%s' "$BODY" | jq -r '.trackingID')'")
[ "$row" = "$(printf 'XXXX\t%s\t1' "$placeholder_id")" ] || fail "unexpected flight row: $row"
