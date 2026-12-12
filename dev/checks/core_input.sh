b64() {
    printf '%s' "$1" | base64 | tr -d '\n'
}

book() {
    sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES ($1, $2, NOW()); SELECT LAST_INSERT_ID();"
}

complete_body() {
    jq -nc --argjson extra "$1" --arg log "$(b64 $'Boarding\nLanded')" --arg data "$(b64 '[{"event":"landed"}]')" \
        '{aircraft: 1, remainingLoad: 120, flightTime: 1.25, landingRate: -150, fuelUsed: 3500, route: ["DCT"], flightLog: $log, flightData: $data, comments: ""} + $extra'
}

charter_body() {
    jq -nc --arg number "$1" --argjson route "${2:-[\"DCT\"]}" \
        '{number: $number, departure: "KJFK", arrival: "KBOS", route: $route, aircraft: 1, cruise: 24000, type: "P", departureTime: "08:00", arrivalTime: "09:15"}'
}

free_flight_id() {
    request POST flights/free/start "$1" "$2"
    printf '%s' "$BODY" | jq -r '.trackingID'
}

other_bid_count() {
    sql "SELECT COUNT(*) FROM phpvms_bids WHERE bidid = $other_bid AND pilotid = 7 AND routeid = 1"
}

# The seed's PIREP 1 is VMS100; phpVMS answers a second PIREP of a flight within PIREP_TIME_CHECK minutes with the first one.
sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
other_bid=$(book 7 1)
cleaned_numbers=("'OR 1 OR'=OR1OR" 'AB\=AB' '=1=1' 'DAL 1421=DAL1421' 'TFD_1=TFD1' 'VMS.1=VMS1' 'VMS12345678=VMS1234567' '...=FREE' '   =FREE' 'G-ABCD=G-ABCD')

check "flights/free/start keeps only the letters, digits and hyphens of a flight number, cut to 10, and starts FREE when none is left"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
for pair in "${cleaned_numbers[@]}"; do
    number="${pair%=*}"
    expected="${pair##*=}"
    request POST flights/free/start "$(jq -nc --arg number "$number" '{flightNumber: $number, departure: "KJFK", arrival: "KBOS"}')" "$session"
    if [ "$STATUS" != 200 ]; then
        fail "$number answered $STATUS: $BODY"
        continue
    fi
    uuid=$(printf '%s' "$BODY" | jq -r '.trackingID')
    stored=$(sql "SELECT flightnum FROM smartCARS3_Flights WHERE uuid = '$uuid'")
    [ "$stored" = "$expected" ] || fail "$number: stored $stored, expected $expected"
done

check "flights/complete of a free flight files the cleaned number sent, keeps the start's when none is left, and touches no other pilot's booking"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
for pair in "'OR 1 OR'=VMSOR1OR" 'AB\=VMSAB' "'\\'=VMS960" '...=VMS960'; do
    number="${pair%=*}"
    expected="${pair##*=}"
    uuid=$(free_flight_id '{"flightNumber":"VMS960","departure":"KJFK","arrival":"KBOS"}' "$session")
    request POST flights/complete "$(complete_body "$(jq -nc --arg uuid "$uuid" --arg number "$number" '{uuid: $uuid, flightNumber: $number}')")" "$session"
    expect_status 200
    pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
    filed=$(sql "SELECT CONCAT(code, flightnum) FROM phpvms_pireps WHERE pirepid = '$pirep_id'")
    [ "$filed" = "$expected" ] || fail "$number: filed $filed, expected $expected"
    sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
done
[ "$(other_bid_count)" = 1 ] || fail "another pilot's booking was removed"

check "flights/charter refuses a number other than letters, digits or hyphens with 422 invalid_request and saves no schedule"
session=$(login 1 password)
schedules_before=$(sql "SELECT COUNT(*) FROM phpvms_schedules")
for number in "'OR 1 OR'" 'VMS\1' '=1' 'VMS 1'; do
    request POST flights/charter "$(charter_body "$number")" "$session"
    if [ "$STATUS" != 422 ] || [ "$(printf '%s' "$BODY" | jq -r '.code' 2>/dev/null)" != invalid_request ]; then
        fail "$number answered $STATUS: $BODY"
    fi
done
[ "$(sql "SELECT COUNT(*) FROM phpvms_schedules")" = "$schedules_before" ] || fail "a refused charter saved a schedule"
[ "$(other_bid_count)" = 1 ] || fail "another pilot's booking was removed"
request POST flights/charter "$(charter_body ' VMS-77 ')" "$session"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
[ "$(sql "SELECT CONCAT(s.code, s.flightnum) FROM phpvms_bids b JOIN phpvms_schedules s ON s.id = b.routeid WHERE b.bidid = '$charter_bid'")" = VMS-77 ] || fail "the charter is not VMS-77"
sql "DELETE FROM phpvms_bids WHERE bidid = '$charter_bid'"

unsafe_route='["GREKI", "BAD'"'"'ONE", "JUDDS", "BACK\\SLASH", "A`B"]'

check "flights/charter saves a route without the waypoints phpVMS could not take"
session=$(login 1 password)
request POST flights/charter "$(charter_body VMS78 "$unsafe_route")" "$session"
expect_status 200
charter_bid=$(printf '%s' "$BODY" | jq -r '.bidID')
[ "$(sql "SELECT s.route FROM phpvms_bids b JOIN phpvms_schedules s ON s.id = b.routeid WHERE b.bidid = '$charter_bid'")" = "GREKI JUDDS" ] || fail "unexpected route: $(sql "SELECT s.route FROM phpvms_bids b JOIN phpvms_schedules s ON s.id = b.routeid WHERE b.bidid = '$charter_bid'")"
sql "DELETE FROM phpvms_bids WHERE bidid = '$charter_bid'"

check "flights/complete files a booked flight's route without the waypoints phpVMS could not take"
session=$(login 1 password)
bid=$(book 1 2)
request POST flights/complete "$(complete_body "{\"bidID\":$bid,\"route\":$unsafe_route}")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(sql "SELECT route FROM phpvms_pireps WHERE pirepid = '$pirep_id'")" = "GREKI JUDDS" ] || fail "unexpected route: $(sql "SELECT route FROM phpvms_pireps WHERE pirepid = '$pirep_id'")"

check "flights/complete files a free flight's route without the waypoints phpVMS could not take"
set_module_config "'freeFlights' => true"
session=$(login 1 password)
uuid=$(free_flight_id '{"flightNumber":"VMS961","departure":"KJFK","arrival":"KBOS"}' "$session")
request POST flights/complete "$(complete_body "{\"uuid\":\"$uuid\",\"route\":$unsafe_route}")" "$session"
expect_status 200
pirep_id=$(printf '%s' "$BODY" | jq -r '.pirepID')
[ "$(sql "SELECT route FROM phpvms_pireps WHERE pirepid = '$pirep_id'")" = "GREKI JUDDS" ] || fail "unexpected route: $(sql "SELECT route FROM phpvms_pireps WHERE pirepid = '$pirep_id'")"
[ "$(other_bid_count)" = 1 ] || fail "another pilot's booking was removed"
