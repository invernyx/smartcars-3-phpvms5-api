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
CUT_FILING_FLAG=/overrides/cut-filing

remove_pirep_listener() {
    rm -rf "$PIREP_LISTENER_DIR"
    rm -f "$UNCONFIRM_FLAG" "$CUT_FILING_FLAG"
}

FILING_PREVIOUS_EXIT_TRAP=$(trap -p EXIT)
run_filing_exit_traps() {
    remove_pirep_listener
    # A run cut while the helper held pilot 1's lock would leave the next area's calls busy.
    if declare -F release_pilot_lock > /dev/null; then
        release_pilot_lock
    fi
    if [ -n "$FILING_PREVIOUS_EXIT_TRAP" ]; then
        eval "set -- ${FILING_PREVIOUS_EXIT_TRAP#trap -- }"
        eval "$1"
    fi
}
trap run_filing_exit_traps EXIT
# A run killed with the flag set leaves the listener on, which would rename the PIREPs table away at every filing.
remove_pirep_listener

# A phpVMS add-on module for these checks only: while UNCONFIRM_FLAG exists it renames the PIREPs table away
# once phpVMS has inserted the PIREP (pirep_filed), so the module cannot read back what phpVMS answered; while
# CUT_FILING_FLAG exists it ends the request there, as a PHP fatal error or a timeout would.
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
        if ($eventinfo[0] === 'pirep_filed' && file_exists('/var/www/overrides/cut-filing')) {
            exit;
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

check "a negative flight time is refused"
request POST flights/complete "$(complete_body "$bid2" "" "" -1)" "$session"
expect_status 400
expect_json .code invalid_request
expect_json .message 'The flight time cannot be negative'
if [ "$(pirep_count 1 200)" != 0 ]; then
    fail "a refused complete filed a PIREP"
fi

check "a flight time that is not a number is refused"
request POST flights/complete "$(complete_body "$bid2" | jq -c '.flightTime = "abc"')" "$session"
expect_status 400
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

check "flights/cancel with a uuid the module does not know and a bidID cancels that booking's flight"
unknown_uuid_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $unknown_uuid_bid}" "$session"
unknown_uuid_flight=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/cancel "{\"uuid\": \"unknownuuid2\", \"bidID\": $unknown_uuid_bid}" "$session"
expect_status 200
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$unknown_uuid_flight'")" = cancelled ] || fail "the booking's flight is $(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$unknown_uuid_flight'")"
sql "DELETE FROM phpvms_bids WHERE bidid = $unknown_uuid_bid"

check "flights/cancel answers a 500 and leaves the flight open when its positions cannot be removed, and a retry cancels it"
failed_cancel_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $failed_cancel_bid}" "$session"
failed_cancel_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(update_body "$failed_cancel_bid" | jq -c --arg uuid "$failed_cancel_uuid" '. + {uuid: $uuid}')" "$session"
sql "CREATE TRIGGER smartcars_check_refuse_position_delete BEFORE DELETE ON smartCARS3_OngoingFlights FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/cancel "{\"uuid\": \"$failed_cancel_uuid\", \"bidID\": $failed_cancel_bid}" "$session"
expect_status 500
request POST flights/cancel "{\"bidID\": $failed_cancel_bid}" "$session"
expect_status 500
sql "DROP TRIGGER smartcars_check_refuse_position_delete"
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$failed_cancel_uuid'")" = open ] || fail "the flight is $(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$failed_cancel_uuid'")"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $failed_cancel_bid")" = 1 ] || fail "the flight's positions changed"
request POST flights/cancel "{\"uuid\": \"$failed_cancel_uuid\", \"bidID\": $failed_cancel_bid}" "$session"
expect_status 200
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$failed_cancel_uuid'")" = cancelled ] || fail "the retry did not cancel the flight"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $failed_cancel_bid")" = 0 ] || fail "the flight's positions are still stored"
sql "DELETE FROM phpvms_bids WHERE bidid = $failed_cancel_bid"

check "flights/cancel of a booking with no flight row answers a 500 when its positions cannot be removed, and a retry removes them"
rowless_cancel_bid=$(book 1 2)
request POST flights/update "$(update_body "$rowless_cancel_bid")" "$session"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $rowless_cancel_bid AND uuid IS NULL")" = 1 ] || fail "the position is not stored by bid, the check cannot run"
sql "CREATE TRIGGER smartcars_check_refuse_position_delete BEFORE DELETE ON smartCARS3_OngoingFlights FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/cancel "{\"bidID\": $rowless_cancel_bid}" "$session"
expect_status 500
sql "DROP TRIGGER smartcars_check_refuse_position_delete"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $rowless_cancel_bid")" = 1 ] || fail "the booking's positions changed"
request POST flights/cancel "{\"bidID\": $rowless_cancel_bid}" "$session"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE bidID = $rowless_cancel_bid")" = 0 ] || fail "the booking's positions are still stored"
sql "DELETE FROM phpvms_bids WHERE bidid = $rowless_cancel_bid"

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

PILOT_LOCK_SQL="CONCAT('smartcars_', LEFT(MD5(DATABASE()), 8), '_pilot_1')"

# Holds pilot 1's lock on a connection of its own, released by release_pilot_lock (KILL); the holder in its SLEEP
# and owning the lock proves GET_LOCK answered 1.
hold_pilot_lock() {
    "${MYSQL[@]}" -N -B -e "SELECT GET_LOCK($PILOT_LOCK_SQL, 0); SELECT SLEEP(60);" > /dev/null 2>&1 &
    pilot_lock_holder=$!
    pilot_lock_holder_id=
    wait_for_sql "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE ID = IS_USED_LOCK($PILOT_LOCK_SQL) AND INFO LIKE 'SELECT SLEEP(%'" "the helper never held the pilot lock" || return 1
    pilot_lock_holder_id=$(sql "SELECT IS_USED_LOCK($PILOT_LOCK_SQL)")
}

release_pilot_lock() {
    [ -n "${pilot_lock_holder_id:-}" ] && sql "KILL $pilot_lock_holder_id"
    [ -n "${pilot_lock_holder:-}" ] && wait "$pilot_lock_holder" 2> /dev/null
    pilot_lock_holder_id=
    pilot_lock_holder=
}

check "flights/complete and flights/cancel of any of the pilot's bookings answer flight_busy while this site's lock on the pilot is held, and flights/start does not wait for it"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
busy_bid=$(book 1 2)
other_busy_bid=$(book 1 1)
hold_pilot_lock
request POST flights/complete "$(complete_body "$busy_bid")" "$session"
expect_status 409
expect_json .code flight_busy
request POST flights/cancel "{\"bidID\": $other_busy_bid}" "$session"
expect_status 409
expect_json .code flight_busy
request POST flights/start "{\"bidID\": $other_busy_bid}" "$session"
expect_status 200
release_pilot_lock
sql "DELETE FROM phpvms_bids WHERE bidid IN ($busy_bid, $other_busy_bid)"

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

check "a flight time sent as a numeric string is filed"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
string_time_bid=$(book 1 2)
request POST flights/complete "$(complete_body "$string_time_bid" | jq -c '.flightTime = "1.5"')" "$session"
expect_status 200
[ "$(sql "SELECT flighttime_stamp FROM phpvms_pireps WHERE pirepid = $(printf '%s' "$BODY" | jq -r .pirepID)")" = 01:30:00 ] || fail "1.5 h sent as a string is not filed as 1:30"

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

check "a later flight on a reused bid does not take kept positions"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
reused_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $reused_bid}" "$session"
reused_first_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(update_body "$reused_bid" | jq -c --arg uuid "$reused_first_uuid" '. + {uuid: $uuid, latitude: 40.1}')" "$session"
sql "CREATE TRIGGER smartcars_check_refuse_flight_data BEFORE INSERT ON smartCARS3_FlightData FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/complete "$(complete_body "$reused_bid" | jq -c --arg uuid "$reused_first_uuid" '. + {uuid: $uuid}')" "$session"
sql "DROP TRIGGER smartcars_check_refuse_flight_data"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$reused_first_uuid'")" = 1 ] || fail "the first flight's positions were not kept, the check cannot run"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "INSERT INTO phpvms_bids (bidid, pilotid, routeid, dateadded) VALUES ($reused_bid, 1, 2, NOW())"
request POST flights/start "{\"bidID\": $reused_bid}" "$session"
reused_second_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(update_body "$reused_bid" | jq -c --arg uuid "$reused_second_uuid" '. + {uuid: $uuid, latitude: 42.2}')" "$session"
request POST flights/complete "$(complete_body "$reused_bid" | jq -c --arg uuid "$reused_second_uuid" '. + {uuid: $uuid}')" "$session"
expect_status 200
reused_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
request GET "pireps/details?id=$reused_pirep" "" "$session"
expect_status 200
expect_json '[.locationData[].latitude] | map(tostring) | join(",")' 42.2
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$reused_first_uuid'")" = 1 ] || fail "the first flight's kept positions were removed"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$reused_second_uuid'")" = 0 ] || fail "the second flight's positions were not removed"
sql "DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $reused_bid"

check "an unknown uuid on a reused bid does not take another flight's kept positions"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
unknown_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $unknown_bid}" "$session"
unknown_first_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(update_body "$unknown_bid" | jq -c --arg uuid "$unknown_first_uuid" '. + {uuid: $uuid, latitude: 40.1}')" "$session"
sql "CREATE TRIGGER smartcars_check_refuse_flight_data BEFORE INSERT ON smartCARS3_FlightData FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/complete "$(complete_body "$unknown_bid" | jq -c --arg uuid "$unknown_first_uuid" '. + {uuid: $uuid}')" "$session"
sql "DROP TRIGGER smartcars_check_refuse_flight_data"
expect_status 200
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$unknown_first_uuid'")" = 1 ] || fail "the first flight's positions were not kept, the check cannot run"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "INSERT INTO phpvms_bids (bidid, pilotid, routeid, dateadded) VALUES ($unknown_bid, 1, 2, NOW())"
request POST flights/update "$(update_body "$unknown_bid" | jq -c '. + {uuid: "unknownflight", latitude: 42.2}')" "$session"
request POST flights/complete "$(complete_body "$unknown_bid" | jq -c '. + {uuid: "unknownflight"}')" "$session"
expect_status 200
request GET "pireps/details?id=$(printf '%s' "$BODY" | jq -r .pirepID)" "" "$session"
expect_status 200
expect_json '[.locationData[].latitude] | map(tostring) | join(",")' 42.2
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND uuid = '$unknown_first_uuid'")" = 1 ] || fail "the first flight's kept positions were removed"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $unknown_bid AND uuid IS NULL")" = 0 ] || fail "the unknown uuid's positions were not removed"
sql "DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $unknown_bid"

check "a filing by bidID alone reads and removes the booking's positions, as smartCARS 3 sends it"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
bid_only_positions=$(book 1 2)
request POST flights/start "{\"bidID\": $bid_only_positions}" "$session"
bid_only_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(update_body "$bid_only_positions" | jq -c --arg uuid "$bid_only_uuid" '. + {uuid: $uuid}')" "$session"
request POST flights/complete "$(complete_body "$bid_only_positions")" "$session"
expect_status 200
request GET "pireps/details?id=$(printf '%s' "$BODY" | jq -r .pirepID)" "" "$session"
expect_json '.locationData | length' 1
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $bid_only_positions")" = 0 ] || fail "the booking's positions were not removed"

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

# Completes with the read-back of the PIREP phpVMS files failing (install_pirep_listener first).
unconfirmed_complete() {
    touch "$UNCONFIRM_FLAG"
    request POST flights/complete "$1" "$2"
    rm -f "$UNCONFIRM_FLAG"
    if table_exists phpvms_pireps_off; then
        sql "RENAME TABLE phpvms_pireps_off TO phpvms_pireps"
    fi
}

flight_row() {
    sql "SELECT CONCAT(state, ':', IFNULL(pirepID, 'null'), ':', IFNULL(filingAfterPirepID, 'null')) FROM smartCARS3_Flights WHERE uuid = '$1'"
}

expect_flight_row() {
    [ "$(flight_row "$1")" = "$2" ] || fail "the flight's row is $(flight_row "$1"), expected $2"
}

last_pirep() {
    sql "SELECT IFNULL(MAX(pirepid), 0) FROM phpvms_pireps"
}

check "a booked flight whose PIREP phpVMS filed but the module cannot read back answers pirep_unconfirmed and is left unconfirmed"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
# With phpVMS's duplicate check on, a second filing would answer the first PIREP and hide a double filing.
set_config PIREP_CHECK_DUPLICATE false
install_pirep_listener
unconfirmed_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $unconfirmed_bid}" "$session"
unconfirmed_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/update "$(update_body "$unconfirmed_bid" | jq -c --arg uuid "$unconfirmed_uuid" '. + {uuid: $uuid}')" "$session"
unconfirmed_body=$(complete_body "$unconfirmed_bid" | jq -c --arg uuid "$unconfirmed_uuid" '. + {uuid: $uuid}')
unconfirmed_bound=$(last_pirep)
unconfirmed_pireps=$(pirep_count 1 200)
unconfirmed_complete "$unconfirmed_body" "$session"
expect_status 500
expect_json .code pirep_unconfirmed
expect_log "but it could not be checked"
[ "$(pirep_count 1 200)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((unconfirmed_pireps + 1))"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $unconfirmed_bid")" = 0 ] || fail "the bid $unconfirmed_bid was booked again"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_FiledFlights WHERE bidID = $unconfirmed_bid")" = 0 ] || fail "the bid $unconfirmed_bid was recorded as filed"
expect_flight_row "$unconfirmed_uuid" "unconfirmed:null:$unconfirmed_bound"

check "flights/divert, flights/cancel and flights/update leave an unconfirmed flight as it is"
request POST flights/divert "{\"uuid\": \"$unconfirmed_uuid\", \"airport\": \"KPHL\"}" "$session"
expect_status 409
expect_json .code flight_not_in_progress
request POST flights/cancel "{\"uuid\": \"$unconfirmed_uuid\"}" "$session"
expect_status 409
expect_json .code flight_not_in_progress
request POST flights/cancel "{\"bidID\": $unconfirmed_bid}" "$session"
expect_status 409
expect_json .code flight_not_in_progress
request POST flights/update "$(update_body "$unconfirmed_bid" | jq -c --arg uuid "$unconfirmed_uuid" '. + {uuid: $uuid}')" "$session"
expect_status 200
expect_flight_row "$unconfirmed_uuid" "unconfirmed:null:$unconfirmed_bound"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $unconfirmed_bid")" = 1 ] || fail "the flight's positions changed"

check "flights/start refuses a booking that holds an unconfirmed flight"
# phpVMS keeps the booking when it removes another of the pilot's bids on the flight number.
sql "INSERT INTO phpvms_bids (bidid, pilotid, routeid, dateadded) VALUES ($unconfirmed_bid, 1, 2, NOW())"
request POST flights/start "{\"bidID\": $unconfirmed_bid}" "$session"
sql "DELETE FROM phpvms_bids WHERE bidid = $unconfirmed_bid"
expect_status 409
expect_json .code pirep_unconfirmed
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_Flights WHERE bidID = $unconfirmed_bid")" = 1 ] || fail "a second flight was started on the booking"

check "a retry of an unconfirmed flight whose PIREPs cannot be read answers pirep_unconfirmed and files nothing"
sql "RENAME TABLE phpvms_pireps TO phpvms_pireps_off"
request POST flights/complete "$unconfirmed_body" "$session"
sql "RENAME TABLE phpvms_pireps_off TO phpvms_pireps"
expect_status 500
expect_json .code pirep_unconfirmed
[ "$(pirep_count 1 200)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((unconfirmed_pireps + 1))"
expect_flight_row "$unconfirmed_uuid" "unconfirmed:null:$unconfirmed_bound"

check "a retry of an unconfirmed booked flight answers the PIREP phpVMS filed, files nothing more and records the filing"
request POST flights/complete "$unconfirmed_body" "$session"
expect_status 200
recovered_pirep=$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200'")
expect_json .pirepID "$recovered_pirep"
[ "$(pirep_count 1 200)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((unconfirmed_pireps + 1))"
expect_flight_row "$unconfirmed_uuid" "filed:$recovered_pirep:$unconfirmed_bound"
[ "$(sql "SELECT pirepID FROM smartCARS3_FiledFlights WHERE pilotID = 1 AND bidID = $unconfirmed_bid")" = "$recovered_pirep" ] || fail "the bid is not recorded with PIREP $recovered_pirep"
[ "$(sql "SELECT trackingID FROM smartCARS3_PirepData WHERE pirepID = $recovered_pirep")" = "$unconfirmed_uuid" ] || fail "the PIREP's values were not recorded"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_FlightData WHERE pilotID = 1 AND pirepID = $recovered_pirep")" = 1 ] || fail "the flight data was not stored"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1 AND bidID = $unconfirmed_bid")" = 0 ] || fail "the flight's positions were not removed"
request POST flights/complete "$unconfirmed_body" "$session"
expect_status 200
expect_json .pirepID "$recovered_pirep"

check "a booked flight sent by its bid alone is left unconfirmed, and a retry by its bid answers the PIREP phpVMS filed"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
bid_only=$(book 1 2)
bid_only_bound=$(last_pirep)
bid_only_pireps=$(pirep_count 1 200)
unconfirmed_complete "$(complete_body "$bid_only")" "$session"
expect_status 500
expect_json .code pirep_unconfirmed
bid_only_uuid=$(sql "SELECT uuid FROM smartCARS3_Flights WHERE pilotID = 1 AND bidID = $bid_only")
expect_flight_row "$bid_only_uuid" "unconfirmed:null:$bid_only_bound"
bid_only_pirep=$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200'")
request POST flights/complete "$(complete_body "$bid_only" | jq -c '. + {uuid: "unknownuuid1"}')" "$session"
expect_status 200
expect_json .pirepID "$bid_only_pirep"
request POST flights/complete "$(complete_body "$bid_only")" "$session"
expect_status 200
expect_json .pirepID "$bid_only_pirep"
[ "$(pirep_count 1 200)" = $((bid_only_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((bid_only_pireps + 1))"

check "a flights/complete by bid alone that waited on the lock recovers the unconfirmed flight a concurrent call left"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
raced_bid=$(book 1 2)
raced_bound=$(last_pirep)
hold_pilot_lock
raced_answer=$(mktemp)
curl -s -o "$raced_answer" -X POST -H 'Content-Type: application/json' -H "Authorization: Bearer $session" \
    --data "$(complete_body "$raced_bid")" "$MODULE_URL/flights/complete" &
raced_waiter=$!
wait_for_sql "SELECT COUNT(*) >= 1 FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT GET_LOCK%' AND STATE = 'User lock'" "the call never waited on the pilot lock"
# What the call holding the lock leaves: its PIREP in, the booking kept, the flight unconfirmed.
sql "INSERT INTO phpvms_pireps ($pirep_columns) SELECT $pirep_copy FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200' ORDER BY pirepid DESC LIMIT 1"
raced_pirep=$(last_pirep)
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, bidID, kind, state, filingAfterPirepID, filingRouteID, filingCode, filingFlightnum, filingDepicao, filingArricao, filingPlannedArrival, filingBids, createdAt, updatedAt) VALUES ('racedflight1', 1, $raced_bid, 'booked', 'unconfirmed', $raced_bound, 2, 'VMS', '200', 'KBOS', 'KJFK', 'KJFK', '[]', UNIX_TIMESTAMP(), UNIX_TIMESTAMP())"
raced_pireps=$(pirep_count 1 200)
release_pilot_lock
wait "$raced_waiter"
[ "$(jq -r .pirepID "$raced_answer")" = "$raced_pirep" ] || fail "the waiting call answered $(cat "$raced_answer"), expected PIREP $raced_pirep"
rm -f "$raced_answer"
[ "$(pirep_count 1 200)" = "$raced_pireps" ] || fail "the waiting call filed again"
expect_flight_row racedflight1 "filed:$raced_pirep:$raced_bound"

check "a retry of an unconfirmed booked flight whose PIREP did not get in files it once"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
lost_bid=$(book 1 2)
lost_bound=$(last_pirep)
lost_pireps=$(pirep_count 1 200)
unconfirmed_complete "$(complete_body "$lost_bid")" "$session"
expect_status 500
expect_json .code pirep_unconfirmed
sql "DELETE FROM phpvms_pireps WHERE pirepid > $lost_bound"
lost_uuid=$(sql "SELECT uuid FROM smartCARS3_Flights WHERE pilotID = 1 AND bidID = $lost_bid")
request POST flights/complete "$(complete_body "$lost_bid")" "$session"
expect_status 200
refiled_pirep=$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '200'")
expect_json .pirepID "$refiled_pirep"
[ "$(pirep_count 1 200)" = $((lost_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((lost_pireps + 1))"
expect_flight_row "$lost_uuid" "filed:$refiled_pirep:$lost_bound"
request POST flights/complete "$(complete_body "$lost_bid")" "$session"
expect_status 200
expect_json .pirepID "$refiled_pirep"
[ "$(pirep_count 1 200)" = $((lost_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((lost_pireps + 1))"

# Files VMS200 again on a new booking, as the pilot may before retrying an unconfirmed flight; sets later_pirep.
file_later_flight() {
    sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
    later_bid=$(book 1 2)
    request POST flights/start "{\"bidID\": $later_bid}" "$session"
    later_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
    request POST flights/complete "$(complete_body "$later_bid" | jq -c --arg uuid "$later_uuid" '. + {uuid: $uuid}')" "$session"
    expect_status 200
    later_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
}

expect_later_flight_untouched() {
    [ "$(sql "SELECT trackingID FROM smartCARS3_PirepData WHERE pirepID = $later_pirep")" = "$later_uuid" ] || fail "the later PIREP's values were replaced"
    [ "$(sql "SELECT pirepID FROM smartCARS3_FiledFlights WHERE pilotID = 1 AND bidID = $later_bid")" = "$later_pirep" ] || fail "the later booking is not recorded with PIREP $later_pirep"
    case "$(flight_row "$later_uuid")" in "filed:$later_pirep:"*) ;; *) fail "the later flight's row is $(flight_row "$later_uuid")" ;; esac
}

check "a late retry of an unconfirmed flight answers its own PIREP, not a later filing of the same schedule"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
late_bid=$(book 1 2)
late_pireps=$(pirep_count 1 200)
unconfirmed_complete "$(complete_body "$late_bid")" "$session"
expect_status 500
late_pirep=$(last_pirep)
file_later_flight
request POST flights/complete "$(complete_body "$late_bid")" "$session"
expect_status 200
expect_json .pirepID "$late_pirep"
[ "$(pirep_count 1 200)" = $((late_pireps + 2)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((late_pireps + 2))"
expect_later_flight_untouched

check "a late retry of an unconfirmed flight whose PIREP did not get in files it, and leaves a later filing of the same schedule"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
late_bid=$(book 1 2)
late_bound=$(last_pirep)
late_pireps=$(pirep_count 1 200)
unconfirmed_complete "$(complete_body "$late_bid")" "$session"
expect_status 500
sql "DELETE FROM phpvms_pireps WHERE pirepid > $late_bound"
file_later_flight
request POST flights/complete "$(complete_body "$late_bid")" "$session"
expect_status 200
[ "$(printf '%s' "$BODY" | jq -r .pirepID)" -gt "$later_pirep" ] 2> /dev/null || fail "answered $(printf '%s' "$BODY" | jq -r .pirepID), not a new PIREP above $later_pirep"
[ "$(pirep_count 1 200)" = $((late_pireps + 2)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((late_pireps + 2))"
expect_later_flight_untouched

check "a retry of an unconfirmed diverted flight answers its PIREP at the diversion and records the diversion once"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
diverted_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $diverted_bid}" "$session"
diverted_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
request POST flights/divert "{\"uuid\": \"$diverted_uuid\", \"airport\": \"KPHL\"}" "$session"
expect_status 200
diverted_body=$(complete_body "$diverted_bid" | jq -c --arg uuid "$diverted_uuid" '. + {uuid: $uuid}')
diverted_pireps=$(pirep_count 1 200)
unconfirmed_complete "$diverted_body" "$session"
expect_status 500
diverted_pirep=$(last_pirep)
[ "$(sql "SELECT arricao FROM phpvms_pireps WHERE pirepid = $diverted_pirep")" = KPHL ] || fail "the PIREP was not filed at the diversion"
request POST flights/complete "$diverted_body" "$session"
expect_status 200
expect_json .pirepID "$diverted_pirep"
[ "$(pirep_count 1 200)" = $((diverted_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((diverted_pireps + 1))"
[ "$(sql "SELECT plannedArrival FROM smartCARS3_PirepData WHERE pirepID = $diverted_pirep")" = KJFK ] || fail "the planned arrival was not recorded"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pirepcomments WHERE pirepid = $diverted_pirep AND comment = 'Diverted from KJFK to KPHL'")" = 1 ] || fail "the diversion comment is not there once"

check "a free flight phpVMS filed but the module cannot read back is left unconfirmed, and a retry answers that PIREP"
set_module_config "'freeFlights' => true"
free_session=$(login 1 password)
request POST flights/free/start '{"flightNumber":"VMS962","departure":"KJFK","arrival":"KBOS"}' "$free_session"
free_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
free_body=$(complete_body 0 | jq -c --arg uuid "$free_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')
free_bound=$(last_pirep)
unconfirmed_pireps=$(pirep_count 1 962)
unconfirmed_complete "$free_body" "$free_session"
expect_status 500
expect_json .code pirep_unconfirmed
[ "$(pirep_count 1 962)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 962) VMS962 PIREPs, expected $((unconfirmed_pireps + 1))"
expect_flight_row "$free_uuid" "unconfirmed:null:$free_bound"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_PirepData WHERE trackingID = '$free_uuid'")" = 0 ] || fail "the flight's PIREP data was recorded"
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE notes = 'smartCARS Free Flight'")" = 0 ] || fail "the stand-in schedule was left"

check "flights/divert and flights/cancel refuse an unconfirmed free flight"
request POST flights/divert "{\"uuid\": \"$free_uuid\", \"airport\": \"KPHL\"}" "$free_session"
expect_status 409
expect_json .code flight_not_in_progress
request POST flights/cancel "{\"uuid\": \"$free_uuid\"}" "$free_session"
expect_status 409
expect_json .code flight_not_in_progress
expect_flight_row "$free_uuid" "unconfirmed:null:$free_bound"

check "a retry of an unconfirmed free flight whose PIREPs cannot be read answers pirep_unconfirmed and files nothing"
sql "RENAME TABLE phpvms_pireps TO phpvms_pireps_off"
request POST flights/complete "$free_body" "$free_session"
sql "RENAME TABLE phpvms_pireps_off TO phpvms_pireps"
expect_status 500
expect_json .code pirep_unconfirmed
[ "$(pirep_count 1 962)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 962) VMS962 PIREPs, expected $((unconfirmed_pireps + 1))"
expect_flight_row "$free_uuid" "unconfirmed:null:$free_bound"

check "a retry of an unconfirmed free flight answers the PIREP phpVMS filed"
request POST flights/complete "$free_body" "$free_session"
expect_status 200
free_pirep=$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '962'")
expect_json .pirepID "$free_pirep"
[ "$(pirep_count 1 962)" = $((unconfirmed_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 962) VMS962 PIREPs, expected $((unconfirmed_pireps + 1))"
expect_flight_row "$free_uuid" "filed:$free_pirep:$free_bound"
[ "$(sql "SELECT trackingID FROM smartCARS3_PirepData WHERE pirepID = $free_pirep")" = "$free_uuid" ] || fail "the PIREP's values were not recorded"
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE notes = 'smartCARS Free Flight'")" = 0 ] || fail "the stand-in schedule was left"

check "a retry of an unconfirmed free flight whose PIREP did not get in files it once"
request POST flights/free/start '{"flightNumber":"VMS963","departure":"KJFK","arrival":"KBOS"}' "$free_session"
lost_free_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
lost_free_body=$(complete_body 0 | jq -c --arg uuid "$lost_free_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')
lost_free_bound=$(last_pirep)
unconfirmed_complete "$lost_free_body" "$free_session"
expect_status 500
expect_json .code pirep_unconfirmed
sql "DELETE FROM phpvms_pireps WHERE pirepid > $lost_free_bound"
request POST flights/complete "$lost_free_body" "$free_session"
expect_status 200
lost_free_pirep=$(sql "SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1 AND flightnum = '963'")
expect_json .pirepID "$lost_free_pirep"
[ "$(pirep_count 1 963)" = 1 ] || fail "pilot 1 has $(pirep_count 1 963) VMS963 PIREPs, expected 1"
expect_flight_row "$lost_free_uuid" "filed:$lost_free_pirep:$lost_free_bound"
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE notes = 'smartCARS Free Flight'")" = 0 ] || fail "the stand-in schedule was left"

# The trigger goes with smartCARS3_Flights, which the next area's seed.sql drops, if a run is cut here.
refuse_flight_marks() {
    sql "CREATE TRIGGER smartcars_check_refuse_flight_mark BEFORE UPDATE ON smartCARS3_Flights FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
}

allow_flight_marks() {
    sql "DROP TRIGGER smartcars_check_refuse_flight_mark"
}

check "a filing that cannot be recorded first answers a 500 without pirep_unconfirmed and files nothing"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
unmarked_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $unmarked_bid}" "$session"
unmarked_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
unmarked_pireps=$(pirep_count 1 200)
refuse_flight_marks
request POST flights/complete "$(complete_body "$unmarked_bid" | jq -c --arg uuid "$unmarked_uuid" '. + {uuid: $uuid}')" "$session"
allow_flight_marks
expect_status 500
expect_json .code null
expect_log "could not be recorded, it is not filed"
[ "$(pirep_count 1 200)" = "$unmarked_pireps" ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $unmarked_pireps"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $unmarked_bid")" = 1 ] || fail "the bid $unmarked_bid was removed"
expect_flight_row "$unmarked_uuid" "open:null:null"
request POST flights/free/start '{"flightNumber":"VMS964","departure":"KJFK","arrival":"KBOS"}' "$free_session"
unmarked_free_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
refuse_flight_marks
request POST flights/complete "$(complete_body 0 | jq -c --arg uuid "$unmarked_free_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')" "$free_session"
allow_flight_marks
expect_status 500
expect_json .code null
[ "$(pirep_count 1 964)" = 0 ] || fail "pilot 1 has $(pirep_count 1 964) VMS964 PIREPs, expected 0"
expect_flight_row "$unmarked_free_uuid" "open:null:null"
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE notes = 'smartCARS Free Flight'")" = 0 ] || fail "the stand-in schedule was left"

# Completes with the request ending inside phpVMS's filing, right after the PIREP's insert.
cut_complete() {
    touch "$CUT_FILING_FLAG"
    request POST flights/complete "$1" "$2"
    rm -f "$CUT_FILING_FLAG"
}

check "a booked filing cut off inside phpVMS leaves the flight unconfirmed, and a retry answers its PIREP without filing again"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
cut_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $cut_bid}" "$session"
cut_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
cut_body=$(complete_body "$cut_bid" | jq -c --arg uuid "$cut_uuid" '. + {uuid: $uuid}')
cut_bound=$(last_pirep)
cut_pireps=$(pirep_count 1 200)
cut_complete "$cut_body" "$session"
[ "$(pirep_count 1 200)" = $((cut_pireps + 1)) ] || fail "the cut filing left $(pirep_count 1 200) VMS200 PIREPs, expected $((cut_pireps + 1))"
expect_flight_row "$cut_uuid" "unconfirmed:null:$cut_bound"
cut_pirep=$(last_pirep)
request POST flights/complete "$cut_body" "$session"
expect_status 200
expect_json .pirepID "$cut_pirep"
[ "$(pirep_count 1 200)" = $((cut_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((cut_pireps + 1))"
expect_flight_row "$cut_uuid" "filed:$cut_pirep:$cut_bound"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $cut_bid")" = 0 ] || fail "the bid $cut_bid is still booked"

check "a free filing cut off inside phpVMS leaves the flight unconfirmed, and a retry answers its PIREP without filing again"
request POST flights/free/start '{"flightNumber":"VMS967","departure":"KJFK","arrival":"KBOS"}' "$free_session"
cut_free_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
cut_free_body=$(complete_body 0 | jq -c --arg uuid "$cut_free_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')
cut_free_bound=$(last_pirep)
cut_complete "$cut_free_body" "$free_session"
[ "$(pirep_count 1 967)" = 1 ] || fail "the cut filing left $(pirep_count 1 967) VMS967 PIREPs, expected 1"
expect_flight_row "$cut_free_uuid" "unconfirmed:null:$cut_free_bound"
request POST flights/complete "$cut_free_body" "$free_session"
expect_status 200
expect_json .pirepID "$(last_pirep)"
[ "$(pirep_count 1 967)" = 1 ] || fail "pilot 1 has $(pirep_count 1 967) VMS967 PIREPs, expected 1"
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules WHERE notes = 'smartCARS Free Flight'")" = 0 ] || fail "the stand-in schedule was left"

check "a recovered unconfirmed filing puts back the pilot's other bid on the flight number that phpVMS removed"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
kept_leg=$(book 1 1)
filed_leg=$(book 1 50)
sql "UPDATE phpvms_schedules SET bidid = $kept_leg WHERE id = 1"
sql "UPDATE phpvms_schedules SET bidid = $filed_leg WHERE id = 50"
kept_leg_row=$(sql "SELECT bidid, pilotid, routeid, dateadded FROM phpvms_bids WHERE bidid = $kept_leg")
legs_pireps=$(pirep_count 1 100)
unconfirmed_complete "$(complete_body "$filed_leg")" "$session"
expect_status 500
expect_json .code pirep_unconfirmed
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $kept_leg")" = 0 ] || fail "phpVMS did not remove the other leg's bid $kept_leg, the check cannot run"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $filed_leg")" = 1 ] || fail "phpVMS removed the filed bid $filed_leg, the check cannot run"
request POST flights/complete "$(complete_body "$filed_leg")" "$session"
expect_status 200
expect_json .pirepID "$(last_pirep)"
[ "$(pirep_count 1 100)" = $((legs_pireps + 1)) ] || fail "pilot 1 has $(pirep_count 1 100) VMS100 PIREPs, expected $((legs_pireps + 1))"
[ "$(sql "SELECT bidid, pilotid, routeid, dateadded FROM phpvms_bids WHERE bidid = $kept_leg")" = "$kept_leg_row" ] || fail "the other leg's bid $kept_leg is not booked as before"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $filed_leg")" = 0 ] || fail "the filed bid $filed_leg is still booked"

check "an unconfirmed free flight retried with another flight number and arrival answers the PIREP its filing put in"
request POST flights/free/start '{"flightNumber":"VMS965","departure":"KJFK","arrival":"KBOS"}' "$free_session"
changed_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
unconfirmed_complete "$(complete_body 0 | jq -c --arg uuid "$changed_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid}')" "$free_session"
expect_status 500
expect_json .code pirep_unconfirmed
changed_pirep=$(last_pirep)
request POST flights/complete "$(complete_body 0 | jq -c --arg uuid "$changed_uuid" 'del(.bidID, .aircraft) + {uuid: $uuid, flightNumber: "VMS966", arrival: "KPHL"}')" "$free_session"
expect_status 200
expect_json .pirepID "$changed_pirep"
[ "$(pirep_count 1 965)" = 1 ] || fail "pilot 1 has $(pirep_count 1 965) VMS965 PIREPs, expected 1"
[ "$(pirep_count 1 966)" = 0 ] || fail "the retry filed VMS966"
[ "$(sql "SELECT COUNT(*) FROM phpvms_pirepcomments WHERE pirepid = $changed_pirep AND comment LIKE 'Diverted%'")" = 0 ] || fail "the retry recorded a diversion"

check "two unconfirmed flights of one pilot on one schedule each answer their own PIREP"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
first_bid=$(book 1 2)
first_bound=$(last_pirep)
pair_pireps=$(pirep_count 1 200)
unconfirmed_complete "$(complete_body "$first_bid")" "$session"
expect_status 500
# The first filing's PIREP did not get in.
sql "DELETE FROM phpvms_pireps WHERE pirepid > $first_bound"
second_bid=$(book 1 2)
unconfirmed_complete "$(complete_body "$second_bid")" "$session"
expect_status 500
second_pirep=$(last_pirep)
request POST flights/complete "$(complete_body "$first_bid")" "$session"
expect_status 200
[ "$(printf '%s' "$BODY" | jq -r .pirepID)" -gt "$second_pirep" ] 2> /dev/null || fail "the first flight answered $(printf '%s' "$BODY" | jq -r .pirepID), not a new PIREP above $second_pirep"
request POST flights/complete "$(complete_body "$second_bid")" "$session"
expect_status 200
expect_json .pirepID "$second_pirep"
[ "$(pirep_count 1 200)" = $((pair_pireps + 2)) ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $((pair_pireps + 2))"

check "a filing that cannot bound the pilot's unconfirmed flights first answers a 500 and files nothing"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, kind, state, filingAfterPirepID, createdAt, updatedAt) VALUES ('uncapped1', 1, 'free', 'unconfirmed', $(last_pirep), UNIX_TIMESTAMP(), UNIX_TIMESTAMP())"
"${MYSQL[@]}" <<'SQL'
DELIMITER //
CREATE TRIGGER smartcars_check_refuse_flight_cap BEFORE UPDATE ON smartCARS3_Flights FOR EACH ROW
BEGIN
    IF NEW.filingBeforePirepID IS NOT NULL AND OLD.filingBeforePirepID IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check';
    END IF;
END //
DELIMITER ;
SQL
uncapped_bid=$(book 1 2)
uncapped_pireps=$(pirep_count 1 200)
request POST flights/complete "$(complete_body "$uncapped_bid")" "$session"
sql "DROP TRIGGER smartcars_check_refuse_flight_cap"
expect_status 500
expect_json .code null
[ "$(pirep_count 1 200)" = "$uncapped_pireps" ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $uncapped_pireps"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $uncapped_bid")" = 1 ] || fail "the bid $uncapped_bid was removed"
sql "DELETE FROM smartCARS3_Flights WHERE uuid = 'uncapped1'"

check "a recovered unconfirmed filing does not book again another bid on the flight number that the pilot removed since"
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
own_leg=$(book 1 1)
unbooked_leg=$(book 1 50)
sql "UPDATE phpvms_schedules SET bidid = $own_leg WHERE id = 1"
sql "UPDATE phpvms_schedules SET bidid = $unbooked_leg WHERE id = 50"
unconfirmed_complete "$(complete_body "$own_leg")" "$session"
expect_status 500
expect_json .code pirep_unconfirmed
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $own_leg")" = 0 ] || fail "phpVMS did not remove the filed bid $own_leg, the check cannot run"
sql "DELETE FROM phpvms_bids WHERE bidid = $unbooked_leg"
sql "UPDATE phpvms_schedules SET bidid = 0 WHERE id = 50"
request POST flights/complete "$(complete_body "$own_leg")" "$session"
expect_status 200
expect_json .pirepID "$(last_pirep)"
[ "$(sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $unbooked_leg")" = 0 ] || fail "the bid $unbooked_leg the pilot removed was booked again"

check "a retry of an unconfirmed booked flight whose schedule was removed since answers its PIREP"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES (61, 'VMS', '610', 'KJFK', 'KBOS', '', '', '1', '24000', 163, '10:00', '11:15', 1.15, '0123456', 150, 'P', '', 1)"
removed_schedule_bid=$(book 1 61)
unconfirmed_complete "$(complete_body "$removed_schedule_bid")" "$session"
expect_status 500
expect_json .code pirep_unconfirmed
removed_schedule_pirep=$(last_pirep)
sql "DELETE FROM phpvms_schedules WHERE id = 61"
request POST flights/complete "$(complete_body "$removed_schedule_bid")" "$session"
expect_status 200
expect_json .pirepID "$removed_schedule_pirep"
[ "$(pirep_count 1 610)" = 1 ] || fail "pilot 1 has $(pirep_count 1 610) VMS610 PIREPs, expected 1"

check "a filing phpVMS takes for a duplicate whose earlier PIREP cannot be read answers a plain 500 and leaves the flight open"
set_config PIREP_CHECK_DUPLICATE true
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
earlier_bid=$(book 1 2)
request POST flights/complete "$(complete_body "$earlier_bid")" "$session"
expect_status 200
duplicate_bid=$(book 1 2)
request POST flights/start "{\"bidID\": $duplicate_bid}" "$session"
duplicate_uuid=$(printf '%s' "$BODY" | jq -r .trackingID)
duplicate_pireps=$(pirep_count 1 200)
unconfirmed_complete "$(complete_body "$duplicate_bid" | jq -c --arg uuid "$duplicate_uuid" '. + {uuid: $uuid}')" "$session"
set_config PIREP_CHECK_DUPLICATE false
expect_status 500
expect_json .code null
expect_log "for a duplicate but the earlier PIREP could not be read"
[ "$(pirep_count 1 200)" = "$duplicate_pireps" ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $duplicate_pireps"
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$duplicate_uuid'")" = open ] || fail "the flight is $(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$duplicate_uuid'")"

# A booking with two flights started on it, the first one's filing left unconfirmed and the booking kept, as phpVMS
# keeps it when it removes another of the pilot's bids on the flight number.
booking_with_unconfirmed_flight() {
    sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
    pair_bid=$(book 1 2)
    request POST flights/start "{\"bidID\": $pair_bid}" "$session"
    pair_first=$(printf '%s' "$BODY" | jq -r .trackingID)
    request POST flights/start "{\"bidID\": $pair_bid}" "$session"
    pair_second=$(printf '%s' "$BODY" | jq -r .trackingID)
    unconfirmed_complete "$(complete_body "$pair_bid" | jq -c --arg uuid "$pair_first" '. + {uuid: $uuid}')" "$session"
    expect_status 500
    expect_json .code pirep_unconfirmed
    pair_pirep=$(last_pirep)
    pair_pireps=$(pirep_count 1 200)
    sql "INSERT INTO phpvms_bids (bidid, pilotid, routeid, dateadded) VALUES ($pair_bid, 1, 2, NOW())"
}

check "a booking whose first flight's filing is unconfirmed refuses flights/start and flights/cancel, and its flights/complete by bid answers that PIREP"
booking_with_unconfirmed_flight
request POST flights/start "{\"bidID\": $pair_bid}" "$session"
expect_status 409
expect_json .code pirep_unconfirmed
request POST flights/cancel "{\"uuid\": \"$pair_second\"}" "$session"
expect_status 409
expect_json .code flight_not_in_progress
request POST flights/cancel "{\"bidID\": $pair_bid}" "$session"
expect_status 409
expect_json .code flight_not_in_progress
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$pair_second'")" = open ] || fail "the second flight was cancelled"
request POST flights/complete "$(complete_body "$pair_bid")" "$session"
expect_status 200
expect_json .pirepID "$pair_pirep"
[ "$(pirep_count 1 200)" = "$pair_pireps" ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $pair_pireps"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_Flights WHERE uuid IN ('$pair_first', '$pair_second') AND state = 'filed' AND pirepID = $pair_pirep")" = 2 ] || fail "the booking's flights are not both filed as PIREP $pair_pirep"

check "a flights/complete of a booking's newer diverted flight files it at its diversion with its tracking id when nothing of the unconfirmed first flight got in"
booking_with_unconfirmed_flight
sql "DELETE FROM phpvms_pireps WHERE pirepid = $pair_pirep"
request POST flights/divert "{\"uuid\": \"$pair_second\", \"airport\": \"KPHL\"}" "$session"
expect_status 200
request POST flights/complete "$(complete_body "$pair_bid" | jq -c --arg uuid "$pair_second" '. + {uuid: $uuid}')" "$session"
expect_status 200
diverted_second=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$(sql "SELECT arricao FROM phpvms_pireps WHERE pirepid = '$diverted_second'")" = KPHL ] || fail "the PIREP was not filed at the diversion"
[ "$(sql "SELECT trackingID FROM smartCARS3_PirepData WHERE pirepID = '$diverted_second'")" = "$pair_second" ] || fail "the PIREP's tracking id is not the named flight's"
[ "$(pirep_count 1 200)" = "$pair_pireps" ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $pair_pireps"

check "a flights/complete of a booking's newer flight that stops before its filing is recorded leaves the unconfirmed first flight unconfirmed"
booking_with_unconfirmed_flight
sql "DELETE FROM phpvms_pireps WHERE pirepid = $pair_pirep"
sql "UPDATE phpvms_schedules SET id = 9999 WHERE id = 2"
request POST flights/complete "$(complete_body "$pair_bid" | jq -c --arg uuid "$pair_second" '. + {uuid: $uuid}')" "$session"
expect_status 404
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$pair_first'")" = unconfirmed ] || fail "the first flight is $(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$pair_first'")"
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$pair_second'")" = open ] || fail "the second flight is $(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = '$pair_second'")"
sql "UPDATE phpvms_schedules SET id = 2 WHERE id = 9999"
request POST flights/complete "$(complete_body "$pair_bid" | jq -c --arg uuid "$pair_second" '. + {uuid: $uuid}')" "$session"
expect_status 200
settled_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
[ "$(pirep_count 1 200)" = "$pair_pireps" ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $pair_pireps"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_Flights WHERE uuid IN ('$pair_first', '$pair_second') AND state = 'filed' AND pirepID = '$settled_pirep'")" = 2 ] || fail "the booking's flights are not both filed as PIREP $settled_pirep"

check "a flights/complete of the newer flight of a booking whose first flight's filing is unconfirmed answers that PIREP"
booking_with_unconfirmed_flight
request POST flights/complete "$(complete_body "$pair_bid" | jq -c --arg uuid "$pair_second" '. + {uuid: $uuid}')" "$session"
expect_status 200
expect_json .pirepID "$pair_pirep"
[ "$(pirep_count 1 200)" = "$pair_pireps" ] || fail "pilot 1 has $(pirep_count 1 200) VMS200 PIREPs, expected $pair_pireps"

clear_module_config
clear_config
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
