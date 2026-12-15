b64() {
    printf '%s' "$1" | base64 | tr -d '\n'
}

book() {
    sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES ($1, $2, NOW()); SELECT LAST_INSERT_ID();"
}

start_flight() {
    request POST flights/start "{\"bidID\":$1}" "$2"
    printf '%s' "$BODY" | jq -r '.trackingID'
}

# phpVMS answers a second PIREP of a flight within PIREP_TIME_CHECK minutes with the first one.
age_pireps() {
    sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
}

update_body() {
    jq -nc --argjson extra "$1" '{timeRemaining: 0.5, latitude: 41.5, longitude: -72.0, heading: 45, altitude: 12000, groundSpeed: 300, distanceRemaining: 90, route: ["DCT"], phase: "cruise", network: "offline", aircraft: 1} + $extra'
}

complete_body() {
    local extra="$1" comment="${2:-}"
    jq -nc --argjson extra "$extra" --arg log "$(b64 $'Boarding\nLanded')" --arg data "$(b64 '[{"event":"landed"}]')" --arg comment "$comment" \
        '{aircraft: 1, remainingLoad: 120, flightTime: 1.25, landingRate: -150, fuelUsed: 3500, route: ["DCT"], flightLog: $log, flightData: $data, comments: $comment} + $extra'
}

divert_body() {
    jq -nc --arg uuid "$1" --arg airport "$2" '{uuid: $uuid, airport: $airport}'
}

flight_row() {
    sql "SELECT state, IFNULL(pirepID, 'NULL'), IFNULL(diversion, 'NULL') FROM smartCARS3_Flights WHERE uuid = '$1'"
}

pirep_data() {
    sql "SELECT IFNULL(trackingID, 'NULL'), IFNULL(plannedArrival, 'NULL') FROM smartCARS3_PirepData WHERE pirepID = $1"
}

age_pireps
session=$(login 1 password)
other_session=$(login 7 password)

check "flights/update by uuid alone updates a started flight and stores its position with the uuid"
bid=$(book 1 1)
uuid=$(start_flight "$bid" "$session")
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $bid AND uuid = '$uuid'")" = 1 ] || fail "the position is not stored with the bid and the uuid"
[ "$(sql "SELECT CONCAT(flightnum, ' ', arricao, ' ', phasedetail) FROM phpvms_acarsdata WHERE pilotid = 1")" = "VMS100 KBOS Cruise" ] || fail "unexpected ACARS row: $(sql 'SELECT flightnum, arricao, phasedetail FROM phpvms_acarsdata WHERE pilotid = 1')"

check "flights/update and flights/complete with another pilot's uuid answer no_active_flight"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$other_session"
expect_status 404
expect_json .code no_active_flight
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}")" "$other_session"
expect_status 404
expect_json .code no_active_flight
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 7")" = 0 ] || fail "a position was stored for pilot 7"
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the flight row changed: $(flight_row "$uuid")"

check "flights/cancel with another pilot's uuid answers 200 and leaves the flight open"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$other_session"
expect_status 200
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the flight row changed: $(flight_row "$uuid")"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$uuid'")" = 1 ] || fail "the flight's positions were removed"

check "a uuid with another bidID answers no_active_flight on update, complete and cancel"
other_bid=$(book 1 2)
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"bidID\":$other_bid}")" "$session"
expect_status 404
expect_json .code no_active_flight
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\",\"bidID\":$other_bid}")" "$session"
expect_status 404
expect_json .code no_active_flight
request POST flights/cancel "{\"uuid\":\"$uuid\",\"bidID\":$other_bid}" "$session"
expect_status 404
expect_json .code no_active_flight
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the flight row changed: $(flight_row "$uuid")"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum IN ('100', '200')")" = 1 ] || fail "a PIREP was filed"
sql "DELETE FROM phpvms_bids WHERE bidid = $other_bid"

check "flights/update and flights/complete without a uuid or a bidID are refused as before"
request POST flights/update "$(update_body '{}')" "$session"
expect_status 400
expect_json .code invalid_request
request POST flights/complete "$(complete_body '{}')" "$session"
expect_status 400
expect_json .code invalid_request

check "flights/complete by uuid alone files the flight, marks the row and records the tracking id"
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}" 'Smooth flight')" "$session"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$pirep" = "$(sql 'SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1')" ] || fail "answered $BODY"
[ "$(flight_row "$uuid")" = "$(printf 'filed\t%s\tNULL' "$pirep")" ] || fail "unexpected flight row: $(flight_row "$uuid")"
[ "$(pirep_data "$pirep")" = "$(printf '%s\tNULL' "$uuid")" ] || fail "unexpected PIREP data: $(pirep_data "$pirep")"
[ "$(sql "SELECT arricao FROM phpvms_pireps WHERE pirepid = $pirep")" = KBOS ] || fail "the PIREP is not filed at KBOS"
[ "$(sql "SELECT GROUP_CONCAT(comment ORDER BY id SEPARATOR '|') FROM phpvms_pirepcomments WHERE pirepid = $pirep")" = "Smooth flight" ] || fail "unexpected comments: $(sql "SELECT GROUP_CONCAT(comment) FROM phpvms_pirepcomments WHERE pirepid = $pirep")"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $bid")" = 0 ] || fail "the bid is still booked"
undiverted_revenue=$(sql "SELECT revenue FROM phpvms_pireps WHERE pirepid = $pirep")

check "a retried flights/complete by uuid answers the filed PIREP and files nothing more"
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 200
expect_json .pirepID "$pirep"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '100'")" = 2 ] || fail "a second PIREP was filed"

check "flights/cancel by uuid after filing answers flight_already_filed"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$session"
expect_status 409
expect_json .code flight_already_filed

check "flights/update by uuid after filing answers 200 and changes nothing"
before=$(sql 'SELECT * FROM phpvms_acarsdata')
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 200
[ "$(sql 'SELECT * FROM phpvms_acarsdata')" = "$before" ] || fail "phpvms_acarsdata changed"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$uuid'")" = 0 ] || fail "a position was stored"

check "flights/divert after filing answers flight_not_in_progress"
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$session"
expect_status 409
expect_json .code flight_not_in_progress

check "flights/cancel of an unknown uuid answers 200"
request POST flights/cancel '{"uuid":"nosuchflight"}' "$session"
expect_status 200

check "flights/cancel by uuid alone cancels the flight, clears its positions and keeps the bid"
age_pireps
bid=$(book 1 2)
uuid=$(start_flight "$bid" "$session")
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$session"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$session"
expect_status 200
[ "$(flight_row "$uuid")" = "$(printf 'cancelled\tNULL\tNULL')" ] || fail "unexpected flight row: $(flight_row "$uuid")"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $bid")" = 0 ] || fail "the flight's positions are still stored"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $bid")" = 1 ] || fail "the bid was removed"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$session"
expect_status 200

check "flights/update by uuid after cancel answers 200 and stores nothing"
before=$(sql 'SELECT * FROM phpvms_acarsdata')
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 200
[ "$(sql 'SELECT * FROM phpvms_acarsdata')" = "$before" ] || fail "phpvms_acarsdata changed"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $bid")" = 0 ] || fail "a position was stored"

check "flights/divert and flights/complete after cancel answer flight_not_in_progress"
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$session"
expect_status 409
expect_json .code flight_not_in_progress
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 409
expect_json .code flight_not_in_progress
[ "$(sql "SELECT COUNT(*) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200'")" = 0 ] || fail "a PIREP was filed"
sql "DELETE FROM phpvms_bids WHERE bidid = $bid"

check "a flight with a bid and no flight row updates, completes and cancels by bidID, and cannot be diverted"
age_pireps
legacy_bid=$(book 1 4)
request POST flights/update "$(update_body "{\"bidID\":$legacy_bid}")" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $legacy_bid AND uuid IS NULL")" = 1 ] || fail "the position is not stored by bid"
request POST flights/divert "{\"bidID\":$legacy_bid,\"airport\":\"KPHL\"}" "$session"
expect_status 404
expect_json .code no_active_flight
request POST flights/divert "$(divert_body nosuchflight KPHL)" "$session"
expect_status 404
expect_json .code no_active_flight
request POST flights/cancel "{\"bidID\":$legacy_bid}" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $legacy_bid")" = 0 ] || fail "the positions are still stored"
request POST flights/complete "$(complete_body "{\"bidID\":$legacy_bid}")" "$session"
expect_status 200
legacy_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$legacy_pirep" = "$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '400'")" ] || fail "answered $BODY"
[ "$(pirep_data "$legacy_pirep")" = "$(printf 'NULL\tNULL')" ] || fail "unexpected PIREP data: $(pirep_data "$legacy_pirep")"
request POST flights/complete "$(complete_body "{\"bidID\":$legacy_bid}")" "$session"
expect_status 200
expect_json .pirepID "$legacy_pirep"
request POST flights/cancel "{\"bidID\":$legacy_bid}" "$session"
expect_status 409
expect_json .code flight_already_filed

check "flights/divert refuses an airport phpVMS does not know"
age_pireps
bid=$(book 1 1)
uuid=$(start_flight "$bid" "$session")
for airport in KXXX KPHLX ''; do
    request POST flights/divert "$(divert_body "$uuid" "$airport")" "$session"
    if [ "$STATUS" != 422 ] || [ "$(printf '%s' "$BODY" | jq -r .code)" != unknown_airport ]; then
        fail "airport '$airport' answered $STATUS: $BODY"
    fi
done
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the flight row changed: $(flight_row "$uuid")"

check "flights/divert answers diversion_disabled while diversions is off"
set_module_config "'diversions' => false"
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$session"
expect_status 422
expect_json .code diversion_disabled
clear_module_config
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the flight row changed: $(flight_row "$uuid")"

check "flights/divert with another pilot's uuid answers no_active_flight"
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$other_session"
expect_status 404
expect_json .code no_active_flight

check "flights/divert records the diversion and the ACARS row shows it after an update"
request POST flights/divert "$(divert_body "$uuid" kphl)" "$session"
expect_status 200
expect_json .status 200
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tKPHL')" ] || fail "unexpected flight row: $(flight_row "$uuid")"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 200
[ "$(sql "SELECT CONCAT(arricao, ' ', phasedetail) FROM phpvms_acarsdata WHERE pilotid = 1")" = "KPHL Diverted" ] || fail "unexpected ACARS row: $(sql 'SELECT arricao, phasedetail FROM phpvms_acarsdata WHERE pilotid = 1')"

check "a diverted flight files at the diversion with a comment, the planned arrival and the schedule's revenue"
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}" 'Weather at destination')" "$session"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$(sql "SELECT CONCAT(code, flightnum, ' ', depicao, ' ', arricao) FROM phpvms_pireps WHERE pirepid = $pirep")" = "VMS100 KJFK KPHL" ] || fail "unexpected PIREP: $(sql "SELECT code, flightnum, depicao, arricao FROM phpvms_pireps WHERE pirepid = $pirep")"
[ "$(sql "SELECT GROUP_CONCAT(CONCAT(pilotid, ':', comment) ORDER BY id SEPARATOR '|') FROM phpvms_pirepcomments WHERE pirepid = $pirep")" = "1:Weather at destination|1:Diverted from KBOS to KPHL" ] || fail "unexpected comments: $(sql "SELECT GROUP_CONCAT(CONCAT(pilotid, ':', comment) ORDER BY id SEPARATOR '|') FROM phpvms_pirepcomments WHERE pirepid = $pirep")"
[ "$(pirep_data "$pirep")" = "$(printf '%s\tKBOS' "$uuid")" ] || fail "unexpected PIREP data: $(pirep_data "$pirep")"
[ "$(sql "SELECT revenue FROM phpvms_pireps WHERE pirepid = $pirep")" = "$undiverted_revenue" ] || fail "revenue $(sql "SELECT revenue FROM phpvms_pireps WHERE pirepid = $pirep"), expected $undiverted_revenue"
[ "$(flight_row "$uuid")" = "$(printf 'filed\t%s\tKPHL' "$pirep")" ] || fail "unexpected flight row: $(flight_row "$uuid")"
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}" 'Weather at destination')" "$session"
expect_status 200
expect_json .pirepID "$pirep"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pirepcomments WHERE pirepid = $pirep")" = 2 ] || fail "a retry added comments"

check "a diversion back to the planned arrival files the planned arrival without a trace"
age_pireps
bid=$(book 1 1)
uuid=$(start_flight "$bid" "$session")
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$session"
expect_status 200
request POST flights/divert "$(divert_body "$uuid" KBOS)" "$session"
expect_status 200
expect_json .status 200
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "unexpected flight row: $(flight_row "$uuid")"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$session"
[ "$(sql "SELECT CONCAT(arricao, ' ', phasedetail) FROM phpvms_acarsdata WHERE pilotid = 1")" = "KBOS Cruise" ] || fail "unexpected ACARS row: $(sql 'SELECT arricao, phasedetail FROM phpvms_acarsdata WHERE pilotid = 1')"
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$(sql "SELECT arricao FROM phpvms_pireps WHERE pirepid = $pirep")" = KBOS ] || fail "the PIREP is not filed at KBOS"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pirepcomments WHERE pirepid = $pirep")" = 0 ] || fail "the PIREP has comments"
[ "$(pirep_data "$pirep")" = "$(printf '%s\tNULL' "$uuid")" ] || fail "unexpected PIREP data: $(pirep_data "$pirep")"

check "a diverted flight filed with its bidID and uuid files at the diversion"
age_pireps
bid=$(book 1 5)
uuid=$(start_flight "$bid" "$session")
request POST flights/divert "$(divert_body "$uuid" KDCA)" "$session"
expect_status 200
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\",\"bidID\":$bid}")" "$session"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$(sql "SELECT arricao FROM phpvms_pireps WHERE pirepid = $pirep")" = KDCA ] || fail "the PIREP is not filed at KDCA"
[ "$(sql "SELECT GROUP_CONCAT(comment) FROM phpvms_pirepcomments WHERE pirepid = $pirep")" = "Diverted from KPHL to KDCA" ] || fail "unexpected comments: $(sql "SELECT GROUP_CONCAT(comment) FROM phpvms_pirepcomments WHERE pirepid = $pirep")"

check "a diverted flight shows Diverted only in the air: Paused and ground phases keep their own text"
age_pireps
bid=$(book 1 1)
uuid=$(start_flight "$bid" "$session")
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$session"
expect_status 200
acars_row() {
    sql "SELECT CONCAT(arricao, ' ', phasedetail) FROM phpvms_acarsdata WHERE pilotid = 1"
}
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"paused\":true}")" "$session"
expect_status 200
[ "$(acars_row)" = "KPHL Paused" ] || fail "paused: $(acars_row)"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"phase\":\"TAXI_IN\"}")" "$session"
expect_status 200
[ "$(acars_row)" = "KPHL Taxi to gate" ] || fail "taxi in: $(acars_row)"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"phase\":\"deboarding\"}")" "$session"
[ "$(acars_row)" = "KPHL Deboarding" ] || fail "deboarding: $(acars_row)"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"phase\":\"cruise\"}")" "$session"
[ "$(acars_row)" = "KPHL Diverted" ] || fail "cruise: $(acars_row)"
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\",\"phase\":\"\"}")" "$session"
[ "$(acars_row)" = "KPHL Diverted" ] || fail "kept phase: $(acars_row)"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$session"
sql "DELETE FROM phpvms_bids WHERE bidid = $bid"

check "a flight cancelled by its bidID alone marks its open row cancelled and cannot be diverted"
bid=$(book 1 2)
uuid=$(start_flight "$bid" "$session")
request POST flights/update "$(update_body "{\"bidID\":$bid}")" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $bid AND uuid = '$uuid'")" = 1 ] || fail "the position is not stored with the open row's uuid"
request POST flights/cancel "{\"bidID\":$bid}" "$session"
expect_status 200
[ "$(flight_row "$uuid")" = "$(printf 'cancelled\tNULL\tNULL')" ] || fail "unexpected flight row: $(flight_row "$uuid")"
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$session"
expect_status 409
expect_json .code flight_not_in_progress
request POST flights/update "$(update_body "{\"bidID\":$bid}")" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $bid AND uuid IS NULL")" = 1 ] || fail "a bid with no open row is not updated as in 1.0.x"
sql "DELETE FROM phpvms_bids WHERE bidid = $bid"

check "a flight filed by its bidID alone marks its open rows filed and records the tracking id"
age_pireps
bid=$(book 1 2)
older=$(start_flight "$bid" "$session")
uuid=$(start_flight "$bid" "$session")
sql "UPDATE smartCARS3_Flights SET createdAt = createdAt - 60 WHERE uuid = '$older'"
request POST flights/divert "$(divert_body "$uuid" KPHL)" "$session"
expect_status 200
request POST flights/complete "$(complete_body "{\"bidID\":$bid}")" "$session"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$(flight_row "$uuid")" = "$(printf 'filed\t%s\tKPHL' "$pirep")" ] || fail "unexpected flight row: $(flight_row "$uuid")"
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$older'")" = filed ] || fail "the older open row of the bid is $(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$older'")"
[ "$(pirep_data "$pirep")" = "$(printf '%s\tKJFK' "$uuid")" ] || fail "unexpected PIREP data: $(pirep_data "$pirep")"
[ "$(sql "SELECT arricao FROM phpvms_pireps WHERE pirepid = $pirep")" = KPHL ] || fail "the PIREP is not filed at KPHL"
request POST flights/divert "$(divert_body "$older" KDCA)" "$session"
expect_status 409
expect_json .code flight_not_in_progress

check "a cancel that sends the bidID of an unbooked started flight answers no_active_flight as in 1.0.x"
bid=$(book 1 2)
uuid=$(start_flight "$bid" "$session")
request POST flights/unbook "{\"bidID\":$bid}" "$session"
expect_status 200
request POST flights/cancel "{\"bidID\":$bid}" "$session"
expect_status 404
expect_json .code no_active_flight
bid=$(book 1 2)
uuid=$(start_flight "$bid" "$session")
request POST flights/unbook "{\"bidID\":$bid}" "$session"
request POST flights/cancel "{\"uuid\":\"$uuid\",\"bidID\":$bid}" "$session"
expect_status 404
expect_json .code no_active_flight

check "a cancel by uuid alone of an unbooked started flight answers 200 and cancels the row"
bid=$(book 1 2)
uuid=$(start_flight "$bid" "$session")
request POST flights/unbook "{\"bidID\":$bid}" "$session"
request POST flights/cancel "{\"uuid\":\"$uuid\"}" "$session"
expect_status 200
[ "$(flight_row "$uuid")" = "$(printf 'cancelled\tNULL\tNULL')" ] || fail "unexpected flight row: $(flight_row "$uuid")"

check "openBidFlight breaks a same-second tie by the latest update"
bid=$(book 1 2)
first=$(start_flight "$bid" "$session")
second=$(start_flight "$bid" "$session")
sql "UPDATE smartCARS3_Flights SET createdAt = 1000000000, updatedAt = IF(uuid = '$first', 1000000100, 1000000050) WHERE uuid IN ('$first', '$second')"
request POST flights/update "$(update_body "{\"bidID\":$bid}")" "$session"
expect_status 200
[ "$(sql "SELECT uuid FROM smartCARS3_OngoingFlights WHERE bidID = $bid")" = "$first" ] || fail "the position went to $(sql "SELECT uuid FROM smartCARS3_OngoingFlights WHERE bidID = $bid"), expected $first"
request POST flights/cancel "{\"bidID\":$bid}" "$session"
sql "DELETE FROM phpvms_bids WHERE bidid = $bid"

check "a booked flight whose PIREP insert fails answers 500, records nothing and keeps its bid; a retry files it"
age_pireps
bid=$(book 1 6)
uuid=$(start_flight "$bid" "$session")
request POST flights/update "$(update_body "{\"uuid\":\"$uuid\"}")" "$session"
sql "CREATE TRIGGER smartcars_check_pirep_insert BEFORE INSERT ON phpvms_pireps FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}")" "$session"
sql "DROP TRIGGER IF EXISTS smartcars_check_pirep_insert"
expect_status 500
[ "$(flight_row "$uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the flight row changed: $(flight_row "$uuid")"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $bid AND pilotid = 1 AND routeid = 6")" = 1 ] || fail "the bid was not restored"
[ "$(sql "SELECT bidid FROM phpvms_schedules WHERE id = 6")" = "$bid" ] || fail "the schedule no longer names the bid"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_FiledFlights WHERE bidID = $bid")" = 0 ] || fail "a filed flight was recorded"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $bid")" -ge 1 ] || fail "the positions were removed"
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\"}")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(sql "SELECT CONCAT(pilotid, ' ', code, flightnum) FROM phpvms_pireps WHERE pirepid = '$pirep_id'")" = "1 VMS600" ] || fail "the retry did not file the flight"
[ "$(pirep_data "$pirep_id")" = "$(printf '%s\tNULL' "$uuid")" ] || fail "unexpected PIREP data: $(pirep_data "$pirep_id")"

check "a booked flight whose PIREP insert fails keeps its own bid even after the same number was filed on another bid; a retry files it"
age_pireps
first_bid=$(book 1 8)
second_bid=$(book 1 8)
first_uuid=$(start_flight "$first_bid" "$session")
request POST flights/complete "$(complete_body "{\"uuid\":\"$first_uuid\"}")" "$session"
expect_status 200
# The first PIREP stays later than the bids were booked, but out of phpVMS's duplicate window.
sql "UPDATE phpvms_bids SET dateadded = NOW() - INTERVAL 10 MINUTE WHERE bidid = $second_bid; UPDATE phpvms_pireps SET submitdate = NOW() - INTERVAL 5 MINUTE WHERE pilotid = 1 AND flightnum = '800'"
second_uuid=$(start_flight "$second_bid" "$session")
sql "CREATE TRIGGER smartcars_check_pirep_insert BEFORE INSERT ON phpvms_pireps FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/complete "$(complete_body "{\"uuid\":\"$second_uuid\"}")" "$session"
sql "DROP TRIGGER IF EXISTS smartcars_check_pirep_insert"
expect_status 500
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $second_bid AND pilotid = 1 AND routeid = 8")" = 1 ] || fail "the second bid was not restored"
[ "$(flight_row "$second_uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the flight row changed: $(flight_row "$second_uuid")"
request POST flights/complete "$(complete_body "{\"uuid\":\"$second_uuid\"}")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(sql "SELECT CONCAT(pilotid, ' ', code, flightnum) FROM phpvms_pireps WHERE pirepid = '$pirep_id'")" = "1 VMS800" ] || fail "the retry did not file the flight"
[ "$(pirep_data "$pirep_id")" = "$(printf '%s\tNULL' "$second_uuid")" ] || fail "unexpected PIREP data: $(pirep_data "$pirep_id")"

check "flights/cancel by uuid cancels only that attempt of a booking, and the other attempt still completes"
age_pireps
bid=$(book 1 2)
first_uuid=$(start_flight "$bid" "$session")
request POST flights/update "$(update_body "{\"uuid\":\"$first_uuid\",\"bidID\":$bid}")" "$session"
second_uuid=$(start_flight "$bid" "$session")
# Positions are kept one per second per pilot and booking.
sleep 1
request POST flights/update "$(update_body "{\"uuid\":\"$second_uuid\",\"bidID\":$bid}")" "$session"
request POST flights/cancel "{\"uuid\":\"$first_uuid\",\"bidID\":$bid}" "$session"
expect_status 200
[ "$(flight_row "$first_uuid")" = "$(printf 'cancelled\tNULL\tNULL')" ] || fail "the cancelled attempt: $(flight_row "$first_uuid")"
[ "$(flight_row "$second_uuid")" = "$(printf 'open\tNULL\tNULL')" ] || fail "the other attempt: $(flight_row "$second_uuid")"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$first_uuid'")" = 0 ] || fail "the cancelled attempt's positions are still stored"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE uuid = '$second_uuid'")" = 1 ] || fail "the other attempt's positions were removed"
request POST flights/complete "$(complete_body "{\"uuid\":\"$second_uuid\",\"bidID\":$bid}")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(flight_row "$second_uuid")" = "$(printf 'filed\t%s\tNULL' "$pirep_id")" ] || fail "the other attempt was not filed: $(flight_row "$second_uuid")"
[ "$(flight_row "$first_uuid")" = "$(printf 'cancelled\tNULL\tNULL')" ] || fail "the cancelled attempt changed: $(flight_row "$first_uuid")"
