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
    '{"departure":"KJFK"}' \
    '{"flightNumber":7,"departure":"KJFK"}' \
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

b64() {
    printf '%s' "$1" | base64 | tr -d '\n'
}

free_update_body() {
    jq -nc --arg uuid "$1" '{uuid: $uuid, timeRemaining: 0.5, latitude: 41.5, longitude: -72.0, heading: 45, altitude: 12000, groundSpeed: 300, distanceRemaining: 90, route: ["DCT"], phase: "cruise", network: "offline"}'
}

free_complete_body() {
    jq -nc --arg uuid "$1" --argjson extra "${2:-{\}}" --arg log "$(b64 $'Boarding\nLanded')" --arg data "$(b64 '[{"event":"landed"}]')" \
        '{uuid: $uuid, remainingLoad: 120, flightTime: 1.25, landingRate: -150, fuelUsed: 3500, route: ["DCT"], flightLog: $log, flightData: $data, comments: ""} + $extra'
}

free_flight_id() {
    free_start "$1" "$2"
    printf '%s' "$BODY" | jq -r '.trackingID'
}

temporary_schedules() {
    sql "SELECT COUNT(*) FROM phpvms_schedules WHERE flighttype = 'H'"
}

sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"

check "flights/update by uuid alone writes the ACARS row of a free flight from its row and stores the position"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS950","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/update "$(free_update_body "$uuid")" "$session"
expect_status 200
acars=$(sql "SELECT CONCAT(flightnum, ' ', depicao, ' ', arricao, ' ', phasedetail) FROM phpvms_acarsdata WHERE pilotid = 1")
[ "$acars" = "VMS950 KJFK KBOS Cruise" ] || fail "unexpected ACARS row: $acars"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$uuid'")" = 1 ] || fail "the position is not stored with the uuid"

check "two positions in the same second are both kept"
same_second_uuid=$(free_flight_id '{"flightNumber":"VMS951","departure":"KJFK","arrival":"KBOS"}' "$session")
# A position of the pilot's free flights in each of the next 30 seconds, so the updates below land in a second that
# already holds one, whatever the clock does between requests.
taken_seconds=$(for second in $(seq 0 29); do printf "(NOW() + INTERVAL %d SECOND, 1, 0, '%s', 45, 40.0, -72.0)," "$second" "$same_second_uuid"; done)
sql "INSERT IGNORE INTO smartCARS3_OngoingFlights (timestamp, pilotID, bidID, uuid, heading, latitude, longitude) VALUES ${taken_seconds%,}"
request POST flights/update "$(free_update_body "$same_second_uuid" | jq -c '.latitude = 41.6')" "$session"
expect_status 200
request POST flights/update "$(free_update_body "$uuid" | jq -c '.latitude = 41.7')" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$same_second_uuid' AND ROUND(latitude, 1) = 41.6")" = 1 ] || fail "the flight's position was not kept beside its own in that second"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$uuid' AND ROUND(latitude, 1) = 41.7")" = 1 ] || fail "the other free flight's position in that second was not kept"
sql "DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND (uuid = '$same_second_uuid' OR ROUND(latitude, 1) = 41.7)"
request POST flights/cancel "$(jq -nc --arg uuid "$same_second_uuid" '{uuid: $uuid}')" "$session"
expect_status 200

check "flights/complete files a free flight under an enabled airline's code, at the arrival sent, as a charter of type H priced from the charter prices"
set_module_config "'freeFlights' => true, 'charter' => array('pricePerPassenger' => 25)"
session=$(login 1 password)
sql "INSERT INTO phpvms_airlines (code, name, enabled) VALUES ('VMA', 'Second Airline', 1)"
request POST flights/complete "$(free_complete_body "$uuid" '{"arrival":"kphl","flightNumber":"VMA123"}')" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
pirep=$(sql "SELECT code, flightnum, depicao, arricao, flighttype, price, \`load\`, gross FROM phpvms_pireps WHERE pirepid = '$pirep_id'")
[ "$pirep" = "$(printf 'VMA\t123\tKJFK\tKPHL\tH\t25\t120\t3000')" ] || fail "unexpected PIREP: $pirep"
[ "$(temporary_schedules)" = 0 ] || fail "a temporary schedule is left: $(sql "SELECT id, code, flightnum FROM phpvms_schedules WHERE flighttype = 'H'")"
[ "$(sql "SELECT CONCAT(state, ' ', pirepID) FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = "filed $pirep_id" ] || fail "the flight row is not filed"
[ "$(sql "SELECT IFNULL(trackingID, 'NULL') FROM smartCARS3_PirepData WHERE pirepID = '$pirep_id'")" = "$uuid" ] || fail "the tracking id is not recorded"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$uuid'")" = 0 ] || fail "the positions were not removed"
request GET "pireps/details?id=$pirep_id" "" "$session"
expect_status 200
expect_json '.locationData | length' 1

check "a retried flights/complete of a free flight answers the same PIREP and files nothing more"
request POST flights/complete "$(free_complete_body "$uuid" '{"arrival":"KPHL","flightNumber":"VMA123"}')" "$session"
expect_status 200
expect_json '.pirepID' "$pirep_id"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pireps WHERE code = 'VMA' AND flightnum = '123'")" = 1 ] || fail "a second PIREP was filed"

check "flights/cancel of a filed free flight answers 409 flight_already_filed"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$session"
expect_status 409
expect_json '.code' flight_already_filed

check "flights/update of a filed free flight answers 200 and changes nothing"
request POST flights/update "$(free_update_body "$uuid")" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$uuid'")" = 0 ] || fail "a position was stored"

check "a free flight number whose prefix is no enabled airline is filed whole under the first enabled airline, at the start's arrival"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
for number in ZZZ77 FREE DAL1421; do
    uuid=$(free_flight_id "{\"flightNumber\":\"$number\",\"departure\":\"KJFK\",\"arrival\":\"KBOS\",\"aircraftID\":1}" "$session")
    request POST flights/update "$(free_update_body "$uuid")" "$session"
    acars=$(sql "SELECT flightnum FROM phpvms_acarsdata WHERE pilotid = 1")
    [ "$acars" = "VMS$number" ] || fail "$number: unexpected ACARS number: $acars"
    request POST flights/complete "$(free_complete_body "$uuid")" "$session"
    expect_status 200
    pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
    pirep=$(sql "SELECT code, flightnum, depicao, arricao, aircraft, flighttype, price FROM phpvms_pireps WHERE pirepid = '$pirep_id'")
    [ "$pirep" = "$(printf 'VMS\t%s\tKJFK\tKBOS\t1\tH\t10' "$number")" ] || fail "$number: unexpected PIREP: $pirep"
done
[ "$(temporary_schedules)" = 0 ] || fail "a temporary schedule is left"

check "flights/complete of a free flight with no arrival files it at XXXX with the placeholder aircraft"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS951","departure":"KJFK"}' "$session")
request POST flights/complete "$(free_complete_body "$uuid" '{"arrival":""}')" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
placeholder_id=$(sql "SELECT id FROM phpvms_aircraft WHERE registration = 'SC-FREE'")
pirep=$(sql "SELECT code, flightnum, depicao, arricao, aircraft FROM phpvms_pireps WHERE pirepid = '$pirep_id'")
[ "$pirep" = "$(printf 'VMS\t951\tKJFK\tXXXX\t%s' "$placeholder_id")" ] || fail "unexpected PIREP: $pirep"

check "flights/complete of a free flight with an unknown arrival answers 422 unknown_arrival_airport and files nothing"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS952","departure":"KJFK","arrival":"KBOS"}' "$session")
for arrival in '"ZZZZ"' '"KLONG"' 7; do
    request POST flights/complete "$(free_complete_body "$uuid" "{\"arrival\":$arrival}")" "$session"
    expect_status 422
    expect_json '.code' unknown_arrival_airport
done
[ "$(sql "SELECT COUNT(*) FROM phpvms_pireps WHERE flightnum = '952'")" = 0 ] || fail "a PIREP was filed"
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = open ] || fail "the flight row is no longer open"
[ "$(temporary_schedules)" = 0 ] || fail "a temporary schedule is left"

check "flights/complete keeps a free flight's number when the one sent has no letter, digit or hyphen"
request POST flights/complete "$(free_complete_body "$uuid" '{"flightNumber":"_ . _"}')" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(sql "SELECT CONCAT(code, flightnum) FROM phpvms_pireps WHERE pirepid = '$pirep_id'")" = VMS952 ] || fail "unexpected flight number: $(sql "SELECT CONCAT(code, flightnum) FROM phpvms_pireps WHERE pirepid = '$pirep_id'")"

check "a free flight numbered like a booked schedule keeps the pilot's bid on it and is filed with that schedule's type and price"
set_module_config "'freeFlights' => true, 'charter' => array('pricePerPassenger' => 25)"
session=$(login 1 password)
bid=$(sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 5, NOW()); SELECT LAST_INSERT_ID();")
uuid=$(free_flight_id '{"flightNumber":"VMS500","departure":"KJFK","arrival":"KPHL"}' "$session")
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $bid AND pilotid = 1 AND routeid = 5")" = 1 ] || fail "the bid on VMS500 was removed"
pirep=$(sql "SELECT p.code, p.flightnum, p.flighttype, p.price, p.gross FROM phpvms_pireps p WHERE p.pilotid = 1 AND p.flightnum = '500' ORDER BY p.pirepid DESC LIMIT 1")
[ "$pirep" = "$(printf 'VMS\t500\tP\t120\t14400')" ] || fail "unexpected PIREP: $pirep"
[ "$(temporary_schedules)" = 0 ] || fail "a temporary schedule is left"
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE id = 5")" = 1 ] || fail "the booked schedule was removed"

check "flights/complete of a free flight removes its temporary schedule when the filing fails"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS953","departure":"KJFK","arrival":"KBOS"}' "$session")
# Live on the dev site's MySQL 5.7 only: 8.0 caches information_schema.TABLES (information_schema_stats_expiry).
schedule_auto_increment() {
    sql "SELECT AUTO_INCREMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'phpvms_schedules'"
}
auto_increment_before=$(schedule_auto_increment)
sql "RENAME TABLE phpvms_bids TO phpvms_bids_off"
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
sql "RENAME TABLE phpvms_bids_off TO phpvms_bids"
expect_status 500
expect_json .message 'The flight could not be checked'
[ "$(schedule_auto_increment)" -gt "$auto_increment_before" ] || fail "no temporary schedule was inserted before the filing failed"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pireps WHERE flightnum = '953'")" = 0 ] || fail "a PIREP was filed"
[ "$(temporary_schedules)" = 0 ] || fail "a temporary schedule is left"
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = open ] || fail "the flight row is no longer open"

check "flights/cancel of an open free flight marks it cancelled, removes its positions, and a later complete answers 409 flight_not_in_progress"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS954","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/update "$(free_update_body "$uuid")" "$session"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$session"
expect_status 200
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = cancelled ] || fail "the flight row is not cancelled"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$uuid'")" = 0 ] || fail "the positions were not removed"
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
expect_status 409
expect_json '.code' flight_not_in_progress

check "flights/update and flights/complete of another pilot's free flight answer 404 no_active_flight"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
other_session=$(login 7 password)
uuid=$(free_flight_id '{"flightNumber":"VMS955","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/update "$(free_update_body "$uuid")" "$other_session"
expect_status 404
expect_json '.code' no_active_flight
request POST flights/complete "$(free_complete_body "$uuid")" "$other_session"
expect_status 404
expect_json '.code' no_active_flight
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = open ] || fail "the flight row changed"

check "a diverted free flight is filed at the diversion airport with its planned arrival kept and the pilot's diversion comment"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS956","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/divert "{\"uuid\":\"$uuid\",\"airport\":\"KDCA\"}" "$session"
expect_status 200
request POST flights/update "$(free_update_body "$uuid")" "$session"
[ "$(sql "SELECT CONCAT(arricao, ' ', phasedetail) FROM phpvms_acarsdata WHERE pilotid = 1")" = "KDCA Diverted" ] || fail "unexpected ACARS row: $(sql "SELECT arricao, phasedetail FROM phpvms_acarsdata WHERE pilotid = 1")"
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(sql "SELECT arricao FROM phpvms_pireps WHERE pirepid = '$pirep_id'")" = KDCA ] || fail "the PIREP is not filed at the diversion airport"
[ "$(sql "SELECT CONCAT(trackingID, ' ', plannedArrival) FROM smartCARS3_PirepData WHERE pirepID = '$pirep_id'")" = "$uuid KBOS" ] || fail "unexpected PIREP data: $(sql "SELECT trackingID, plannedArrival FROM smartCARS3_PirepData WHERE pirepID = '$pirep_id'")"
[ "$(sql "SELECT comment FROM phpvms_pirepcomments WHERE pirepid = '$pirep_id'")" = "Diverted from KBOS to KDCA" ] || fail "the diversion comment is missing"

check "a free flight numbered like a cargo schedule is filed with that schedule's type and a cargo load"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS700","departure":"KDCA","arrival":"KJFK"}' "$session")
request POST flights/complete "$(free_complete_body "$uuid" '{"passengers":100,"cargo":5000}')" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
pirep=$(sql "SELECT flighttype, \`load\` FROM phpvms_pireps WHERE pirepid = '$pirep_id'")
[ "$pirep" = "$(printf 'C\t5000')" ] || fail "unexpected PIREP type and load: $pirep"

check "the ACARS row of a free flight cuts the number to the column's 11 characters"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"DAL1421XYZ","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/update "$(free_update_body "$uuid")" "$session"
expect_status 200
[ "$(sql "SELECT flightnum FROM phpvms_acarsdata WHERE pilotid = 1")" = VMSDAL1421X ] || fail "unexpected ACARS number: $(sql "SELECT flightnum FROM phpvms_acarsdata WHERE pilotid = 1")"

check "flights/complete of a free flight files a sent aircraft the pilot may fly, and keeps the row's for one refused"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
placeholder_id=$(sql "SELECT id FROM phpvms_aircraft WHERE registration = 'SC-FREE'")
uuid=$(free_flight_id '{"flightNumber":"VMS957","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/complete "$(free_complete_body "$uuid" '{"aircraft":1}')" "$session"
expect_status 200
[ "$(sql "SELECT aircraft FROM phpvms_pireps WHERE pirepid = '$(printf '%s' "$BODY" | jq -r '.pirepID')'")" = 1 ] || fail "the sent aircraft was not filed"
uuid=$(free_flight_id '{"flightNumber":"VMS958","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/complete "$(free_complete_body "$uuid" '{"aircraft":2}')" "$session"
expect_status 200
[ "$(sql "SELECT aircraft FROM phpvms_pireps WHERE pirepid = '$(printf '%s' "$BODY" | jq -r '.pirepID')'")" = "$placeholder_id" ] || fail "the disabled aircraft was filed"

check "flights/complete of a free flight files XXXX for a row airport no longer known"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS959","departure":"KJFK","arrival":"KDCA"}' "$session")
sql "DELETE FROM phpvms_airports WHERE icao = 'KDCA'"
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
sql "INSERT INTO phpvms_airports (id, icao, name, country, lat, lng, hub, fuelprice, chartlink) VALUES (4, 'KDCA', 'Ronald Reagan Washington National', 'USA', 38.8521, -77.0377, 0, 0, '')"
expect_status 200
[ "$(sql "SELECT CONCAT(depicao, ' ', arricao) FROM phpvms_pireps WHERE pirepid = '$(printf '%s' "$BODY" | jq -r '.pirepID')'")" = "KJFK XXXX" ] || fail "the unknown arrival was filed"

check "flights/complete of a free flight answers 422 invalid_request when no airline is enabled"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS960","departure":"KJFK","arrival":"KBOS"}' "$session")
sql "UPDATE phpvms_airlines SET enabled = 0"
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
sql "UPDATE phpvms_airlines SET enabled = 1"
expect_status 422
expect_json '.code' invalid_request
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = open ] || fail "the flight row is no longer open"

fail_pirep_inserts() {
    sql "CREATE TRIGGER smartcars_check_pirep_insert BEFORE INSERT ON phpvms_pireps FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
}

allow_pirep_inserts() {
    sql "DROP TRIGGER IF EXISTS smartcars_check_pirep_insert"
}

check "a free flight whose PIREP insert fails answers 500, records nothing and keeps the pilot's bids; a retry files it"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
bid=$(sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 8, NOW()); SELECT LAST_INSERT_ID();")
uuid=$(free_flight_id '{"flightNumber":"VMS800","departure":"KPHL","arrival":"KBOS"}' "$session")
request POST flights/update "$(free_update_body "$uuid")" "$session"
pirep_data_before=$(sql "SELECT COUNT(*) FROM smartCARS3_PirepData")
fail_pirep_inserts
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
allow_pirep_inserts
expect_status 500
[ "$(sql "SELECT CONCAT(state, ' ', IFNULL(pirepID, 'NULL')) FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = "open NULL" ] || fail "the flight row changed: $(sql "SELECT state, pirepID FROM smartCARS3_Flights WHERE uuid = '$uuid'")"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_PirepData")" = "$pirep_data_before" ] || fail "PIREP data was recorded"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $bid")" = 1 ] || fail "the bid on VMS800 was not restored"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$uuid'")" = 1 ] || fail "the positions were removed"
[ "$(temporary_schedules)" = 0 ] || fail "a temporary schedule is left"
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(sql "SELECT CONCAT(pilotid, ' ', code, flightnum) FROM phpvms_pireps WHERE pirepid = '$pirep_id'")" = "1 VMS800" ] || fail "the retry did not file the flight"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $bid")" = 1 ] || fail "the bid on VMS800 was removed by the retry"

check "flights/free/start drops the characters of a flight number outside printable ASCII, and flights/complete keeps the start's number when nothing is left"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id "$(jq -nc '{flightNumber: "ZZ\u4e2d1", departure: "KJFK", arrival: "KBOS"}')" "$session")
[ "$(sql "SELECT flightnum FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = ZZ1 ] || fail "unexpected number: $(sql "SELECT flightnum FROM smartCARS3_Flights WHERE uuid = '$uuid'")"
uuid=$(free_flight_id "$(jq -nc '{flightNumber: "VMS9\u00e91", departure: "KJFK", arrival: "KBOS"}')" "$session")
[ "$(sql "SELECT flightnum FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = VMS91 ] || fail "unexpected number: $(sql "SELECT flightnum FROM smartCARS3_Flights WHERE uuid = '$uuid'")"
uuid=$(free_flight_id '{"flightNumber":"VMS961","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/complete "$(free_complete_body "$uuid" "$(jq -nc '{flightNumber: "\u4e2d"}')")" "$session"
expect_status 200
[ "$(sql "SELECT CONCAT(code, flightnum) FROM phpvms_pireps WHERE pirepid = '$(printf '%s' "$BODY" | jq -r '.pirepID')'")" = VMS961 ] || fail "the start's number was not kept"

check "a free flight filed while its row cannot be marked answers the PIREP, and a retry finds it without filing again"
set_module_config "'freeFlights' => true"
set_config PIREP_CHECK_DUPLICATE false
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS970","departure":"KJFK","arrival":"KBOS"}' "$session")
# Only the filed mark is refused: the filing is recorded on the row before phpVMS files it.
"${MYSQL[@]}" <<'SQL'
DELIMITER //
CREATE TRIGGER smartcars_check_flight_update BEFORE UPDATE ON smartCARS3_Flights FOR EACH ROW
BEGIN
    IF NEW.state = 'filed' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check';
    END IF;
END //
DELIMITER ;
SQL
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
sql "DROP TRIGGER IF EXISTS smartcars_check_flight_update"
expect_status 200
expect_json '.pirepID' "$pirep_id"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '970'")" = 1 ] || fail "the retry filed again"
request POST flights/complete "$(free_complete_body "$uuid")" "$session"
expect_status 200
expect_json '.pirepID' "$pirep_id"
[ "$(sql "SELECT CONCAT(state, ' ', pirepID) FROM smartCARS3_Flights WHERE uuid = '$uuid'")" = "filed $pirep_id" ] || fail "a later retry did not mark the row filed"
clear_config
