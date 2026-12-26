charter_body() {
    jq -nc --arg number "$1" --arg departure "$2" --argjson aircraft "$3" \
        '{number: $number, departure: $departure, arrival: "KBOS", route: ["DCT"], aircraft: $aircraft, cruise: 24000, type: "P", departureTime: "08:00", arrivalTime: "09:15"}'
}

bid_aircraft_rows() {
    sql "SELECT CONCAT(bidID, ':', aircraftID) FROM smartCARS3_BidAircraft ORDER BY bidID"
}

pilot1=$(login 1 password)
pilot7=$(login 7 password)

check "book records the bid on the schedule as the website does"
request POST flights/book '{"flightID":"1"}' "$pilot1"
expect_status 200
pilot1_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
if [ "$(sql 'SELECT bidid FROM phpvms_schedules WHERE id = 1')" != "$pilot1_bid" ]; then
    fail "phpvms_schedules.bidid of schedule 1 is not $pilot1_bid"
fi

check "a schedule another pilot booked is refused while DISABLE_SCHED_ON_BID is on"
request POST flights/book '{"flightID":"1"}' "$pilot7"
expect_status 409
expect_json .code flight_already_booked
expect_json .message 'A different pilot has already booked this flight'
set_config DISABLE_SCHED_ON_BID false
request POST flights/book '{"flightID":"1"}' "$pilot7"
expect_status 200
pilot7_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
clear_config

check "the pilot's own second booking of a schedule is refused"
set_config DISABLE_SCHED_ON_BID false
request POST flights/book '{"flightID":"1"}' "$pilot1"
expect_status 409
expect_json .code flight_already_booked
expect_json .message 'You have already booked this flight'
clear_config

check "a disabled or unknown schedule, or an unknown aircraft, is refused"
request POST flights/book '{"flightID":"3"}' "$pilot1"
expect_status 404
expect_json .message 'A flight with this ID could not be found'
request POST flights/book '{"flightID":"99"}' "$pilot1"
expect_status 404
expect_json .message 'A flight with this ID could not be found'
request POST flights/book '{"flightID":"2","aircraftID":99}' "$pilot1"
expect_status 400
expect_json .code invalid_request
request POST flights/book '{"flightID":"2","aircraftID":2}' "$pilot1"
expect_status 400
expect_json .code invalid_request
if [ "$(sql 'SELECT COUNT(*) FROM phpvms_bids WHERE routeid IN (2, 3, 99)')" != 0 ]; then
    fail "a refused booking left a bid"
fi

check "a second booking is refused while DISABLE_BIDS_ON_BID is on"
set_config DISABLE_BIDS_ON_BID true
request POST flights/book '{"flightID":"2"}' "$pilot1"
expect_status 409
expect_json .code booking_limit
expect_json .message 'You already have a booking'
clear_config

check "rebook acts only on the pilot's own bid and a known aircraft"
before=$(bid_aircraft_rows)
request POST flights/rebook "{\"bidID\":$pilot1_bid,\"aircraftID\":1}" "$pilot7"
expect_status 404
expect_json .code booking_not_found
if [ "$(bid_aircraft_rows)" != "$before" ]; then
    fail "smartCARS3_BidAircraft changed after another pilot's rebook"
fi
request POST flights/rebook "{\"bidID\":$pilot1_bid,\"aircraftID\":99}" "$pilot1"
expect_status 400
expect_json .code invalid_request
request POST flights/rebook "{\"bidID\":$pilot1_bid,\"aircraftID\":1}" "$pilot1"
expect_status 200
expect_json .bidID "$pilot1_bid"
if [ "$(bid_aircraft_rows)" != "$pilot1_bid:1" ]; then
    fail "expected smartCARS3_BidAircraft to hold $pilot1_bid:1, got $(bid_aircraft_rows)"
fi

check "start acts only on the pilot's own bid"
request POST flights/start "{\"bidID\":$pilot7_bid}" "$pilot1"
expect_status 404
expect_json .code booking_not_found
request POST flights/start "{\"bidID\":$pilot1_bid}" "$pilot1"
expect_status 200
tracking_id=$(printf '%s' "$BODY" | jq -r '.trackingID')
if ! printf '%s' "$tracking_id" | grep -Eq '^[0-9a-zA-Z]{12}$'; then
    fail "trackingID is not 12 alphanumeric characters: $tracking_id"
fi

check "unbook removes the pilot's own bid and clears it on the schedule"
request POST flights/unbook "{\"bidID\":$pilot7_bid}" "$pilot1"
expect_status 404
expect_json .code booking_not_found
sql "UPDATE phpvms_schedules SET bidid = $pilot1_bid WHERE id = 1"
request POST flights/unbook "{\"bidID\":$pilot1_bid}" "$pilot1"
expect_status 200
if [ "$(sql 'SELECT bidid FROM phpvms_schedules WHERE id = 1')" != 0 ]; then
    fail "phpvms_schedules.bidid of schedule 1 is not 0"
fi
if [ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $pilot1_bid")" != 0 ]; then
    fail "the bid row is still there"
fi
request POST flights/unbook "{\"bidID\":$pilot1_bid}" "$pilot1"
expect_status 404
expect_json .code booking_not_found

check "charter files an unknown airline code under the VA's first airline"
request POST flights/charter "$(charter_body ZZZ123 KJFK 1)" "$pilot1"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
if [ "$(sql "SELECT COUNT(*) FROM phpvms_airlines WHERE code = 'ZZZ'")" != 0 ]; then
    fail "charter created airline ZZZ"
fi
if [ "$(sql "SELECT CONCAT(s.code, ':', s.flightnum, ':', s.enabled) FROM phpvms_bids b JOIN phpvms_schedules s ON s.id = b.routeid WHERE b.bidid = '$charter_bid'")" != "VMS:123:0" ]; then
    fail "the charter schedule is not VMS 123, disabled"
fi

check "charter keeps a known airline code and the price comes from the sample config"
request POST flights/charter "$(charter_body VMS456 KJFK 1)" "$pilot7"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
if [ "$(sql "SELECT CONCAT(s.code, ':', s.flightnum, ':', s.price) FROM phpvms_bids b JOIN phpvms_schedules s ON s.id = b.routeid WHERE b.bidid = '$charter_bid'")" != "VMS:456:10" ]; then
    fail "the charter schedule is not VMS 456 at the sample's price of 10"
fi

check "charter refuses an unknown flight type with invalid_request"
request POST flights/charter "$(charter_body VMS463 KJFK 1 | jq -c '.type = "X"')" "$pilot1"
expect_status 400
expect_json .code invalid_request
expect_json .message 'Invalid type for type (expected `C` or `P` [Raw Type: `string`])'

check "charter refuses an unknown airport or aircraft and leaves no schedule"
schedules_before=$(sql 'SELECT COUNT(*) FROM phpvms_schedules')
request POST flights/charter "$(charter_body VMS457 ZZZZ 1)" "$pilot1"
expect_status 422
expect_json .code unknown_airport
request POST flights/charter "$(charter_body VMS458 KJFK 99)" "$pilot1"
expect_status 422
expect_json .code invalid_request
if [ "$(sql 'SELECT COUNT(*) FROM phpvms_schedules')" != "$schedules_before" ]; then
    fail "a refused charter left a schedule"
fi

check "a charter the bid rules refuse leaves no schedule"
schedules_before=$(sql 'SELECT COUNT(*) FROM phpvms_schedules')
set_config DISABLE_BIDS_ON_BID true
request POST flights/charter "$(charter_body VMS459 KJFK 1)" "$pilot1"
expect_status 409
expect_json .code booking_limit
clear_config
if [ "$(sql 'SELECT COUNT(*) FROM phpvms_schedules')" != "$schedules_before" ]; then
    fail "the refused charter left its schedule"
fi

check "unbooking a charter deletes its schedule and its bid"
request POST flights/charter "$(charter_body VMS460 KJFK 1)" "$pilot1"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
charter_schedule=$(sql "SELECT routeid FROM phpvms_bids WHERE bidid = '$charter_bid'")
request POST flights/unbook "{\"bidID\":$charter_bid}" "$pilot1"
expect_status 200
expect_empty_body
if [ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE id = '$charter_schedule'")" != 0 ]; then
    fail "the charter schedule $charter_schedule is still there"
fi
if [ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = '$charter_bid'")" != 0 ]; then
    fail "the charter bid is still there"
fi

check "unbook removes a bid whose schedule's aircraft is gone"
request POST flights/book '{"flightID":"2"}' "$pilot1"
expect_status 200
orphan_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
sql "UPDATE phpvms_schedules SET aircraft = '99' WHERE id = 2"
request POST flights/unbook "{\"bidID\":$orphan_bid}" "$pilot1"
expect_status 200
expect_empty_body
if [ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = '$orphan_bid'")" != 0 ]; then
    fail "the bid is still there"
fi
if [ "$(sql 'SELECT bidid FROM phpvms_schedules WHERE id = 2')" != 0 ]; then
    fail "phpvms_schedules.bidid of schedule 2 is not 0"
fi

check "charter files a disabled airline's code under the VA's first enabled airline"
sql "INSERT INTO phpvms_airlines (id, code, name, enabled) VALUES (2, 'DIS', 'Disabled Airlines', 0)"
request POST flights/charter "$(charter_body DIS789 KJFK 1)" "$pilot7"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
if [ "$(sql "SELECT CONCAT(s.code, ':', s.flightnum) FROM phpvms_bids b JOIN phpvms_schedules s ON s.id = b.routeid WHERE b.bidid = '$charter_bid'")" != "VMS:789" ]; then
    fail "the charter schedule is not VMS 789"
fi

check "book replaces an older aircraft row left for a bid id handed out again"
sql "DELETE FROM phpvms_bids"
sql "UPDATE phpvms_schedules SET bidid = 0"
next_bid=$(sql "SELECT AUTO_INCREMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'phpvms_bids'")
sql "REPLACE INTO smartCARS3_BidAircraft (bidID, aircraftID) VALUES ($next_bid, 2)"
request POST flights/book '{"flightID":"2","aircraftID":1}' "$pilot1"
expect_status 200
expect_json .bidID "$next_bid"
if [ "$(sql "SELECT aircraftID FROM smartCARS3_BidAircraft WHERE bidID = $next_bid")" != 1 ]; then
    fail "the bid's aircraft is not 1"
fi

check "book removes the bid and answers booking_failed when the aircraft cannot be stored"
sql "DELETE FROM phpvms_bids"
sql "UPDATE phpvms_schedules SET bidid = 0"
sql "DROP TABLE smartCARS3_BidAircraft"
request POST flights/book '{"flightID":"1","aircraftID":1}' "$pilot1"
expect_status 500
expect_json .code booking_failed
if [ "$(sql 'SELECT COUNT(*) FROM phpvms_bids')" != 0 ]; then
    fail "the booking was kept"
fi
if [ "$(sql 'SELECT bidid FROM phpvms_schedules WHERE id = 1')" != 0 ]; then
    fail "schedule 1 is still marked as booked"
fi
sql "DROP TABLE smartCARS3_Schema"

check "rebook answers booking_failed when the aircraft cannot be stored"
request POST flights/book '{"flightID":"2"}' "$pilot1"
expect_status 200
rebook_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
sql "CREATE TRIGGER smartcars_check_refuse_bid_aircraft BEFORE INSERT ON smartCARS3_BidAircraft FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/rebook "{\"bidID\":$rebook_bid,\"aircraftID\":1}" "$pilot1"
sql "DROP TRIGGER smartcars_check_refuse_bid_aircraft"
expect_status 500
expect_json .code booking_failed
expect_json .message 'The booking could not be saved'

check "book still answers booking_failed when the bid cannot be removed after the aircraft failed"
sql "DELETE FROM phpvms_bids"
sql "UPDATE phpvms_schedules SET bidid = 0"
sql "CREATE TRIGGER smartcars_check_refuse_bid_aircraft BEFORE INSERT ON smartCARS3_BidAircraft FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
sql "CREATE TRIGGER smartcars_check_refuse_bid_delete BEFORE DELETE ON phpvms_bids FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/book '{"flightID":"1","aircraftID":1}' "$pilot1"
sql "DROP TRIGGER smartcars_check_refuse_bid_delete"
sql "DROP TRIGGER smartcars_check_refuse_bid_aircraft"
expect_status 500
expect_json .code booking_failed
expect_json .message 'The booking could not be saved'

check "unbook answers 500 and keeps the charter schedule when the bid cannot be removed"
request POST flights/charter "$(charter_body VMS461 KJFK 1)" "$pilot1"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
charter_schedule=$(sql "SELECT routeid FROM phpvms_bids WHERE bidid = '$charter_bid'")
sql "CREATE TRIGGER smartcars_check_refuse_bid_delete BEFORE DELETE ON phpvms_bids FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/unbook "{\"bidID\":$charter_bid}" "$pilot1"
sql "DROP TRIGGER smartcars_check_refuse_bid_delete"
expect_status 500
expect_json .message 'The booking could not be removed'
if [ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE id = '$charter_schedule'")" != 1 ]; then
    fail "the charter schedule was deleted while its bid stayed"
fi

check "unbook removes the charter schedule and its aircraft when only the schedule reset fails"
request POST flights/charter "$(charter_body VMS462 KJFK 1)" "$pilot1"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
charter_schedule=$(sql "SELECT routeid FROM phpvms_bids WHERE bidid = '$charter_bid'")
sql "REPLACE INTO smartCARS3_BidAircraft (bidID, aircraftID) VALUES ($charter_bid, 1)"
sql "CREATE TRIGGER smartcars_check_refuse_schedule_reset BEFORE UPDATE ON phpvms_schedules FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/unbook "{\"bidID\":$charter_bid}" "$pilot1"
sql "DROP TRIGGER smartcars_check_refuse_schedule_reset"
expect_status 200
expect_empty_body
if [ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = '$charter_bid'")" != 0 ]; then
    fail "the charter bid is still there"
fi
if [ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE id = '$charter_schedule'")" != 0 ]; then
    fail "the charter schedule $charter_schedule is still there"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_BidAircraft WHERE bidID = '$charter_bid'")" != 0 ]; then
    fail "the charter's aircraft row is still there"
fi
