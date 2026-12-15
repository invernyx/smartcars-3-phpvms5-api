b64() {
    printf '%s' "$1" | base64 | tr -d '\n'
}

book() {
    sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES ($1, $2, NOW()); SELECT LAST_INSERT_ID();"
}

update_body() {
    jq -nc --argjson bid "$1" '{bidID: $bid, timeRemaining: 0.5, latitude: 42.36, longitude: -71.0, heading: 45, altitude: 1200, groundSpeed: 140, distanceRemaining: 5, route: ["DCT"], phase: "approach", network: "offline", aircraft: 1}'
}

complete_body() {
    local bid="$1" log="${2:-$(b64 $'Boarding\nLanded')}" data="${3:-$(b64 '[{"event":"landed"}]')}" hours="${4:-1.25}"
    jq -nc --argjson bid "$bid" --arg log "$log" --arg data "$data" --argjson hours "$hours" '{bidID: $bid, aircraft: 1, remainingLoad: 120, flightTime: $hours, landingRate: -150, fuelUsed: 3500, route: ["DCT"], flightLog: $log, flightData: $data, comments: ""}'
}

# One argument holds at most 128 KiB on Linux, so a long body goes to curl as a file.
post_file() {
    : > /tmp/check-body
    mark_log
    STATUS=$(curl -s -o /tmp/check-body -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
        -H "Authorization: Bearer $3" --data-binary "@$2" "$MODULE_URL/$1")
    BODY=$(cat /tmp/check-body)
}

pirep_count() {
    sql "SELECT COUNT(*) FROM phpvms_pireps WHERE pilotid = $1 AND code = 'VMS' AND flightnum = '$2'"
}

PIREP_LISTENER_DIR=/site-modules/SmartcarsCheckPirepListener
UNCONFIRM_FLAG=/overrides/unconfirm-pirep

remove_pirep_listener() {
    rm -rf "$PIREP_LISTENER_DIR"
    rm -f "$UNCONFIRM_FLAG"
}

FILING_PREVIOUS_EXIT_TRAP=$(trap -p EXIT)
run_filing_exit_traps() {
    remove_pirep_listener
    if [ -n "$FILING_PREVIOUS_EXIT_TRAP" ]; then
        eval "set -- ${FILING_PREVIOUS_EXIT_TRAP#trap -- }"
        eval "$1"
    fi
}
trap run_filing_exit_traps EXIT
# A run killed with the flag set leaves the listener on, which would rename the PIREPs table away at every filing.
remove_pirep_listener

# A phpVMS add-on module for these checks only: while UNCONFIRM_FLAG exists it renames the PIREPs table away
# once phpVMS has inserted the PIREP (pirep_filed), so the module cannot read back what phpVMS answered.
install_pirep_listener() {
    remove_pirep_listener
    mkdir -p "$PIREP_LISTENER_DIR"
    cat > "$PIREP_LISTENER_DIR/SmartcarsCheckPirepListener.php" <<'PHP'
<?php
class SmartcarsCheckPirepListener extends CodonModule
{
    public function __construct()
    {
        parent::__construct();
        CodonEvent::addListener('SmartcarsCheckPirepListener', array('pirep_filed'));
    }

    public function EventListener($eventinfo)
    {
        if ($eventinfo[0] === 'pirep_filed' && file_exists('/var/www/overrides/unconfirm-pirep')) {
            DB::query('RENAME TABLE ' . TABLE_PREFIX . 'pireps TO ' . TABLE_PREFIX . 'pireps_off');
        }
    }
}
PHP
}

# phpVMS answers a second PIREP for the same flight within PIREP_TIME_CHECK minutes with the first one;
# the seed's PIREP 1 is VMS100, so move it out of that window.
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"

session=$(login 1 password)
bid=$(book 1 1)
request POST flights/update "$(update_body "$bid")" "$session"

check "flights/complete files the flight and answers its PIREP"
request POST flights/complete "$(complete_body "$bid")" "$session"
expect_status 200
expect_json .pirepID "$(sql 'SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1')"
filed_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)

check "a retried flights/complete answers the same PIREP and files nothing more"
request POST flights/complete "$(complete_body "$bid")" "$session"
expect_status 200
expect_json .pirepID "$filed_pirep"
if [ "$(pirep_count 1 100)" != 2 ]; then
    fail "pilot 1 has $(pirep_count 1 100) VMS100 PIREPs, expected 2 (the seed's and this one)"
fi

check "flights/cancel for a filed flight is refused"
request POST flights/cancel "{\"bidID\": $bid}" "$session"
expect_status 409
expect_json .code flight_already_filed

check "flights/cancel for an unknown bid answers no_active_flight"
request POST flights/cancel '{"bidID": 999}' "$session"
expect_status 404
expect_json .code no_active_flight

check "flights/update for a filed flight answers 200 and changes nothing"
before=$(sql 'SELECT * FROM phpvms_acarsdata')
request POST flights/update "$(update_body "$bid")" "$session"
expect_status 200
if [ "$(sql 'SELECT * FROM phpvms_acarsdata')" != "$before" ]; then
    fail "phpvms_acarsdata changed"
fi

check "flights/update for an unknown bid answers no_active_flight"
request POST flights/update "$(update_body 999)" "$session"
expect_status 404
expect_json .code no_active_flight

check "flights/complete for an unknown bid answers no_active_flight"
request POST flights/complete "$(complete_body 999)" "$session"
expect_status 404
expect_json .code no_active_flight

bid2=$(book 1 2)

check "flights/complete with flightData that is not base64 is refused"
request POST flights/complete "$(complete_body "$bid2" "" '%%%not base64%%%')" "$session"
expect_status 422
expect_json .code invalid_request

check "flights/complete with flightData that is not a JSON array is refused"
request POST flights/complete "$(complete_body "$bid2" "" "$(b64 'not json')")" "$session"
expect_status 422
expect_json .code invalid_request

check "flights/complete with flightData that is a JSON object is refused"
request POST flights/complete "$(complete_body "$bid2" "" "$(b64 '{"a":1}')")" "$session"
expect_status 422
expect_json .code invalid_request

check "flights/complete with a flightLog that is not base64 is refused"
request POST flights/complete "$(complete_body "$bid2" '%%%not base64%%%')" "$session"
expect_status 422
expect_json .code invalid_request
if [ "$(pirep_count 1 200)" != 0 ]; then
    fail "a refused complete filed a PIREP"
fi

check "flights/cancel for an ongoing flight clears its positions"
request POST flights/update "$(update_body "$bid2")" "$session"
request POST flights/cancel "{\"bidID\": $bid2}" "$session"
expect_status 200
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $bid2")" != 0 ]; then
    fail "the flight's positions are still stored"
fi

check "flights/complete with no flights/update before it files the flight"
request POST flights/complete "$(complete_body "$bid2")" "$session"
expect_status 200
expect_json .pirepID "$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200'")"
if [ "$(pirep_count 1 200)" != 1 ]; then
    fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected 1"
fi

check "a second bid on a flight phpVMS treats as a duplicate answers and records the earlier PIREP"
bid3=$(book 1 1)
request POST flights/complete "$(complete_body "$bid3")" "$session"
expect_status 200
expect_json .pirepID "$filed_pirep"
if [ "$(pirep_count 1 100)" != 2 ]; then
    fail "pilot 1 has $(pirep_count 1 100) VMS100 PIREPs, expected 2"
fi
if [ "$(sql "SELECT pirepID FROM smartCARS3_FiledFlights WHERE pilotID = 1 AND bidID = $bid3")" != "$filed_pirep" ]; then
    fail "the bid is not recorded with PIREP $filed_pirep"
fi

check "two flights/complete sent at once file one PIREP"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
bid4=$(book 1 2)
body=$(complete_body "$bid4")
concurrent=$(mktemp -d)
for n in 1 2; do
    curl -s -o "$concurrent/$n" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
        -H "Authorization: Bearer $session" --data "$body" "$MODULE_URL/flights/complete" > "$concurrent/$n.status" &
done
wait
if [ "$(pirep_count 1 200)" != 2 ]; then
    fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected 2 (one per bid)"
fi
statuses="$(cat "$concurrent/1.status") $(cat "$concurrent/2.status")"
case "$statuses" in
    "200 200")
        if [ "$(jq -r .pirepID "$concurrent/1")" != "$(jq -r .pirepID "$concurrent/2")" ]; then
            fail "the two answers carry different PIREPs: $(cat "$concurrent/1") $(cat "$concurrent/2")"
        fi
        ;;
    "200 409" | "409 200")
        if ! grep -q flight_busy "$concurrent/1" "$concurrent/2"; then
            fail "the 409 is not flight_busy: $(cat "$concurrent/1") $(cat "$concurrent/2")"
        fi
        ;;
    *)
        fail "unexpected statuses $statuses: $(cat "$concurrent/1") $(cat "$concurrent/2")"
        ;;
esac

check "a filed bid's id handed out again is filed as a new flight"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "INSERT INTO phpvms_bids (bidid, pilotid, routeid, dateadded) VALUES ($bid, 1, 1, NOW())"
request POST flights/complete "$(complete_body "$bid")" "$session"
expect_status 200
if [ "$(printf '%s' "$BODY" | jq -r .pirepID)" = "$filed_pirep" ]; then
    fail "answered the earlier PIREP $filed_pirep"
fi
if [ "$(pirep_count 1 100)" != 3 ]; then
    fail "pilot 1 has $(pirep_count 1 100) VMS100 PIREPs, expected 3"
fi

check "filing one of two bids on legs with the same flight number removes only that bid, and a retry answers its PIREP"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES (50, 'VMS', '100', 'KBOS', 'KJFK', '', '', '1', '24000', 163, '10:00', '11:15', 1.15, '0123456', 150, 'P', '', 1)"
first_leg=$(book 1 1)
second_leg=$(book 1 50)
sql "UPDATE phpvms_schedules SET bidid = $first_leg WHERE id = 1"
sql "UPDATE phpvms_schedules SET bidid = $second_leg WHERE id = 50"
first_leg_row=$(sql "SELECT bidid, pilotid, routeid, dateadded FROM phpvms_bids WHERE bidid = $first_leg")
request POST flights/complete "$(complete_body "$second_leg")" "$session"
expect_status 200
leg_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $second_leg")" != 0 ]; then
    fail "the filed bid $second_leg is still booked"
fi
request POST flights/complete "$(complete_body "$second_leg")" "$session"
expect_status 200
expect_json .pirepID "$leg_pirep"
if [ "$(pirep_count 1 100)" != 4 ]; then
    fail "pilot 1 has $(pirep_count 1 100) VMS100 PIREPs, expected 4"
fi
if [ "$(sql "SELECT bidid, pilotid, routeid, dateadded FROM phpvms_bids WHERE bidid = $first_leg")" != "$first_leg_row" ]; then
    fail "the other leg's bid $first_leg is not booked as before"
fi
if [ "$(sql "SELECT bidid FROM phpvms_schedules WHERE id = 1")" != "$first_leg" ]; then
    fail "schedule 1 no longer points at the other leg's bid $first_leg"
fi
if [ "$(sql "SELECT bidid FROM phpvms_schedules WHERE id = 50")" != 0 ]; then
    fail "schedule 50 still points at the filed bid"
fi

check "flights/complete answers flight_busy while this site's lock on the bid is held"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
busy_bid=$(book 1 2)
lock_name="smartcars_$(printf '%s' phpvms | md5sum | cut -c1-8)_bid_$busy_bid"
sql "SELECT GET_LOCK('$lock_name', 0), SLEEP(15)" > /dev/null &
lock_holder=$!
sleep 1
request POST flights/complete "$(complete_body "$busy_bid")" "$session"
expect_status 409
expect_json .code flight_busy
kill "$lock_holder" 2> /dev/null
wait "$lock_holder" 2> /dev/null
sql "DELETE FROM phpvms_bids WHERE bidid = $busy_bid"

check "a bid another filing removed while failing to record it is not restored"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
raced_first_leg=$(book 1 1)
raced_second_leg=$(book 1 50)
pirep_columns='pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, submitdate, modifieddate, accepted, log, `load`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata'
pirep_copy='pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, NOW(), NOW(), accepted, log, `load`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata'
sql "CREATE TRIGGER smartcars_check_race_pirep AFTER INSERT ON smartCARS3_FiledFlights FOR EACH ROW INSERT INTO phpvms_pireps ($pirep_columns) SELECT $pirep_copy FROM phpvms_pireps WHERE pirepid = 1"
sql "CREATE TRIGGER smartcars_check_race_bid AFTER INSERT ON smartCARS3_FiledFlights FOR EACH ROW DELETE FROM phpvms_bids WHERE bidid = $raced_first_leg"
request POST flights/complete "$(complete_body "$raced_second_leg")" "$session"
sql "DROP TRIGGER smartcars_check_race_bid"
sql "DROP TRIGGER smartcars_check_race_pirep"
expect_status 200
if [ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $raced_first_leg")" != 0 ]; then
    fail "the bid $raced_first_leg filed by the other request was booked again"
fi

check "files 0.99333 h as 1:00 and 1.999 h as 2:00"
for rounding in 0.99333:01:00:00 1.999:02:00:00; do
    sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
    rounding_bid=$(book 1 2)
    request POST flights/complete "$(complete_body "$rounding_bid" "" "" "${rounding%%:*}")" "$session"
    expect_status 200
    stamp=$(sql "SELECT flighttime_stamp FROM phpvms_pireps WHERE pirepid = $(printf '%s' "$BODY" | jq -r .pirepID)")
    [ "$stamp" = "${rounding#*:}" ] || fail "${rounding%%:*} h is filed as $stamp, expected ${rounding#*:}"
done

check "keeps the positions when the flight data cannot be stored"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
kept_bid=$(book 1 2)
request POST flights/update "$(update_body "$kept_bid")" "$session"
sql "CREATE TRIGGER smartcars_check_refuse_flight_data BEFORE INSERT ON smartCARS3_FlightData FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/complete "$(complete_body "$kept_bid")" "$session"
sql "DROP TRIGGER smartcars_check_refuse_flight_data"
expect_status 200
expect_json .pirepID "$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200'")"
expect_log "the flight data of PIREP $(printf '%s' "$BODY" | jq -r .pirepID) could not be stored"
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $kept_bid")" != 1 ]; then
    fail "the flight's positions were removed"
fi

check "keeps a free flight's positions when its flight data cannot be stored"
set_module_config "'freeFlights' => true"
free_session=$(login 1 password)
request POST flights/free/start '{"flightNumber":"VMS960","departure":"KJFK","arrival":"KBOS"}' "$free_session"
free_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(jq -nc --arg uuid "$free_uuid" '{uuid: $uuid, timeRemaining: 0.5, latitude: 41.5, longitude: -72.0, heading: 45, altitude: 12000, groundSpeed: 300, distanceRemaining: 90, route: ["DCT"], phase: "cruise", network: "offline"}')" "$free_session"
sql "CREATE TRIGGER smartcars_check_refuse_flight_data BEFORE INSERT ON smartCARS3_FlightData FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/complete "$(complete_body 0 | jq -c --arg uuid "$free_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')" "$free_session"
sql "DROP TRIGGER smartcars_check_refuse_flight_data"
expect_status 200
expect_log "the flight data of PIREP $(printf '%s' "$BODY" | jq -r .pirepID) could not be stored"
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$free_uuid'")" != 1 ]; then
    fail "the flight's positions were removed"
fi
clear_module_config

check "keeps the positions when they cannot be read, and still stores the flight log"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
unread_bid=$(book 1 2)
request POST flights/update "$(update_body "$unread_bid")" "$session"
sql "ALTER TABLE smartCARS3_OngoingFlights CHANGE heading headingAway FLOAT NOT NULL"
request POST flights/complete "$(complete_body "$unread_bid")" "$session"
sql "ALTER TABLE smartCARS3_OngoingFlights CHANGE headingAway heading FLOAT NOT NULL"
expect_status 200
unread_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
expect_json .pirepID "$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200'")"
expect_log "the locations of bid $unread_bid could not be read, its positions are kept"
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $unread_bid")" != 1 ]; then
    fail "the flight's positions were removed"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_FlightData WHERE pilotID = 1 AND pirepID = $unread_pirep")" != 1 ]; then
    fail "the flight log of PIREP $unread_pirep was not stored"
fi

check "keeps a free flight's positions when they cannot be read, and still stores the flight log"
set_module_config "'freeFlights' => true"
free_session=$(login 1 password)
# A free flight's positions are keyed (timestamp, pilot, bid 0): the row the check above kept would take this second's.
sql "DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = 0"
request POST flights/free/start '{"flightNumber":"VMS961","departure":"KJFK","arrival":"KBOS"}' "$free_session"
free_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(jq -nc --arg uuid "$free_uuid" '{uuid: $uuid, timeRemaining: 0.5, latitude: 41.5, longitude: -72.0, heading: 45, altitude: 12000, groundSpeed: 300, distanceRemaining: 90, route: ["DCT"], phase: "cruise", network: "offline"}')" "$free_session"
sql "ALTER TABLE smartCARS3_OngoingFlights CHANGE heading headingAway FLOAT NOT NULL"
request POST flights/complete "$(complete_body 0 | jq -c --arg uuid "$free_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')" "$free_session"
sql "ALTER TABLE smartCARS3_OngoingFlights CHANGE headingAway heading FLOAT NOT NULL"
expect_status 200
unread_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
expect_log "the locations of flight $free_uuid could not be read, its positions are kept"
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$free_uuid'")" != 1 ]; then
    fail "the flight's positions were removed"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_FlightData WHERE pilotID = 1 AND pirepID = $unread_pirep")" != 1 ]; then
    fail "the flight log of PIREP $unread_pirep was not stored"
fi
clear_module_config

check "a PIREP phpVMS filed but the module cannot read back answers pirep_unconfirmed and gives no bid back"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
install_pirep_listener
unconfirmed_bid=$(book 1 2)
unconfirmed_pireps=$(pirep_count 1 200)
touch "$UNCONFIRM_FLAG"
request POST flights/complete "$(complete_body "$unconfirmed_bid")" "$session"
rm -f "$UNCONFIRM_FLAG"
table_exists phpvms_pireps_off && sql "RENAME TABLE phpvms_pireps_off TO phpvms_pireps"
expect_status 500
expect_json .code pirep_unconfirmed
expect_log "but it could not be checked"
[ "$(pirep_count 1 200)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((unconfirmed_pireps + 1))"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $unconfirmed_bid")" = 0 ] || fail "the bid $unconfirmed_bid was booked again"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_FiledFlights WHERE bidID = $unconfirmed_bid")" = 0 ] || fail "the bid $unconfirmed_bid was recorded as filed"

check "a free flight phpVMS filed but the module cannot read back answers pirep_unconfirmed and stays open"
set_module_config "'freeFlights' => true"
free_session=$(login 1 password)
request POST flights/free/start '{"flightNumber":"VMS962","departure":"KJFK","arrival":"KBOS"}' "$free_session"
free_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
unconfirmed_pireps=$(pirep_count 1 962)
touch "$UNCONFIRM_FLAG"
request POST flights/complete "$(complete_body 0 | jq -c --arg uuid "$free_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')" "$free_session"
rm -f "$UNCONFIRM_FLAG"
table_exists phpvms_pireps_off && sql "RENAME TABLE phpvms_pireps_off TO phpvms_pireps"
expect_status 500
expect_json .code pirep_unconfirmed
[ "$(pirep_count 1 962)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 962) VMS962 PIREPs, expected $((unconfirmed_pireps + 1))"
[ "$(sql "SELECT CONCAT(state, ':', IFNULL(pirepID, 'null')) FROM smartCARS3_Flights WHERE uuid = '$free_uuid'")" = open:null ] || fail "the flight's row is $(sql "SELECT CONCAT(state, ':', IFNULL(pirepID, 'null')) FROM smartCARS3_Flights WHERE uuid = '$free_uuid'")"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_PirepData WHERE trackingID = '$free_uuid'")" = 0 ] || fail "the flight's PIREP data was recorded"
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE notes = 'smartCARS Free Flight'")" = 0 ] || fail "the stand-in schedule was left"
clear_module_config
remove_pirep_listener

check "stores a long flight's data"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
long_bid=$(book 1 2)
request POST flights/update "$(update_body "$long_bid")" "$session"
long_flight=$(mktemp -d)
head -c 75000 /dev/urandom | base64 | tr -d '\n' > "$long_flight/message"
jq -nc --rawfile message "$long_flight/message" '[{eventTimestamp: "10:00", message: $message}]' | base64 | tr -d '\n' > "$long_flight/data"
complete_body "$long_bid" | jq -c --rawfile data "$long_flight/data" '.flightData = $data' > "$long_flight/body"
post_file flights/complete "$long_flight/body" "$session"
expect_status 200
long_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(sql "SELECT LENGTH(log) > 65535 FROM smartCARS3_FlightData WHERE pirepID = $long_pirep")" != 1 ]; then
    fail "the stored flight data is not over 64 KiB: $(sql "SELECT LENGTH(log) FROM smartCARS3_FlightData WHERE pirepID = $long_pirep")"
fi
request GET "pireps/details?id=$long_pirep" "" "$session"
expect_status 200
if [ "$(printf '%s' "$BODY" | jq -r '.flightData[0].message')" != "$(cat "$long_flight/message")" ]; then
    fail "pireps/details does not answer the flight data as filed"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $long_bid")" != 0 ]; then
    fail "the flight's positions were not removed"
fi
rm -rf "$long_flight"

check "a database error after the PIREP is filed still answers the PIREP"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
broken_first_leg=$(book 1 1)
broken_second_leg=$(book 1 50)
sql "DROP TABLE smartCARS3_FiledFlights, smartCARS3_BidAircraft, smartCARS3_OngoingFlights, smartCARS3_FlightData"
request POST flights/complete "$(complete_body "$broken_second_leg")" "$session"
expect_status 200
expect_json .pirepID "$(sql 'SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1')"
if [ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $broken_second_leg")" != 0 ]; then
    fail "the filed bid $broken_second_leg is still booked"
fi
sql "DROP TABLE smartCARS3_Schema"
