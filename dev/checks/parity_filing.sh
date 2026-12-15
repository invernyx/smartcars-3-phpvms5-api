SC4_AGENT='User-Agent: smartCARS/4.0.0'
SC4_LONG_AGENT='User-Agent: smartCARS/4.1.0 (abcdefghijklmnopqrst)'
SC3_AGENT='User-Agent: smartCARS/3.3.15'
NO_AGENT='User-Agent:'

pf_b64() {
    printf '%s' "$1" | base64 | tr -d '\n'
}

pf_book() {
    sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES ($1, $2, NOW()); SELECT LAST_INSERT_ID();"
}

# phpVMS answers a second PIREP for the same flight within PIREP_TIME_CHECK minutes with the first one.
pf_age_pireps() {
    sql "UPDATE phpvms_pireps SET submitdate = submitdate - INTERVAL 1 DAY"
}

# pf_complete_body BID [JSON merged over a body smartCARS 3 sends]
pf_complete_body() {
    local extra="${2:-}"
    [ -n "$extra" ] || extra='{}'
    jq -nc --argjson bid "$1" --arg log "$(pf_b64 $'Boarding\nLanded')" --arg data "$(pf_b64 '[{"event":"landed"}]')" --argjson extra "$extra" \
        '{bidID: $bid, aircraft: 1, remainingLoad: 5000, flightTime: 1.25, landingRate: -150, fuelUsed: 3500, route: ["DCT"], flightLog: $log, flightData: $data, comments: ""} + $extra'
}

# pf_update_body BID [JSON merged over a body smartCARS 3 sends]
pf_update_body() {
    local extra="${2:-}"
    [ -n "$extra" ] || extra='{}'
    jq -nc --argjson bid "$1" --argjson extra "$extra" \
        '{bidID: $bid, timeRemaining: 0.5, latitude: 42.36, longitude: -71.0, heading: 45, altitude: 1200, groundSpeed: 140, distanceRemaining: 5, route: ["DCT"], phase: "approach", network: "offline", aircraft: 1} + $extra'
}

pf_pirep() {
    sql "SELECT $2 FROM phpvms_pireps WHERE pirepid = $1"
}

pf_acars() {
    sql "SELECT $1 FROM phpvms_acarsdata WHERE pilotid = 1"
}

pf_age_pireps
session=$(login 1 password)

full_values='{"score": 86.6, "cruiseLevel": 35000, "blockFuel": 12000.5, "zfw": 120000, "blockOffTime": "2026-12-01T10:00:00Z", "blockOnTime": "2026-12-01T13:30:00+02:00", "blockTime": 1.5, "passengers": 120, "cargo": 2000, "network": "VATSIM", "simVersion": "MSFS 2024"}'

check "flights/complete answers the filed PIREP's status pending"
bid=$(pf_book 1 1)
request POST flights/complete "$(pf_complete_body "$bid" "$full_values")" "$session" "$SC4_AGENT"
expect_status 200
expect_json .pirepID "$(sql 'SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1')"
expect_json .status pending
full_pirep=$(printf '%s' "$BODY" | jq -r .pirepID)

check "flights/complete stores the filed flight's values in one module row"
row=$(sql "SELECT pilotID, score, cruiseLevel, blockFuel, zfw, blockOffTime, blockOnTime, blockTime, passengers, cargo, network, simVersion FROM smartCARS3_PirepData WHERE pirepID = $full_pirep")
expected=$(printf '1\t87\t35000\t12000.5\t120000\t2026-12-01 10:00:00\t2026-12-01 11:30:00\t90\t120\t2000\tVATSIM\tMSFS 2024')
if [ "$row" != "$expected" ]; then
    fail "the module row is '$row', expected '$expected'"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_PirepData WHERE pirepID = $full_pirep")" != 1 ]; then
    fail "PIREP $full_pirep does not have exactly one module row"
fi

check "passengers sent on a passenger flight are filed as the PIREP's load"
if [ "$(pf_pirep "$full_pirep" '`load`')" != 120 ]; then
    fail "the load is $(pf_pirep "$full_pirep" '`load`'), expected 120"
fi

check "a retried flights/complete answers the PIREP's current status and keeps its module row"
sql "UPDATE phpvms_pireps SET accepted = 1 WHERE pirepid = $full_pirep"
request POST flights/complete "$(pf_complete_body "$bid" '{"score": 10, "passengers": 7}')" "$session" "$SC4_AGENT"
expect_status 200
expect_json .pirepID "$full_pirep"
expect_json .status accepted
if [ "$(sql "SELECT score, passengers FROM smartCARS3_PirepData WHERE pirepID = $full_pirep")" != "$(printf '87\t120')" ]; then
    fail "the retry rewrote the module row: $(sql "SELECT score, passengers FROM smartCARS3_PirepData WHERE pirepID = $full_pirep")"
fi

check "a rejected PIREP answers status rejected, and another value leaves status out"
sql "UPDATE phpvms_pireps SET accepted = 2 WHERE pirepid = $full_pirep"
request POST flights/complete "$(pf_complete_body "$bid")" "$session"
expect_json .status rejected
sql "UPDATE phpvms_pireps SET accepted = 3 WHERE pirepid = $full_pirep"
request POST flights/complete "$(pf_complete_body "$bid")" "$session"
expect_status 200
expect_json .pirepID "$full_pirep"
expect_json 'has("status")' false

check "a filing phpVMS takes as a duplicate writes nothing of its own onto the earlier PIREP"
# Without its flight data row the earlier PIREP stands for one filed on the website, where no key would stop a new row.
sql "DELETE FROM smartCARS3_FlightData WHERE pirepID = $full_pirep"
before=$(sql "SELECT * FROM smartCARS3_PirepData WHERE pirepID = $full_pirep")
before_pirep=$(sql "SELECT \`load\`, distance, aircraft, source FROM phpvms_pireps WHERE pirepid = $full_pirep")
duplicate_bid=$(pf_book 1 1)
request POST flights/complete "$(pf_complete_body "$duplicate_bid" '{"score": 12, "passengers": 33, "distanceFlown": 400, "cruiseLevel": 10000}')" "$session" "$SC4_LONG_AGENT"
expect_status 200
expect_json .pirepID "$full_pirep"
if [ "$(sql "SELECT * FROM smartCARS3_PirepData WHERE pirepID = $full_pirep")" != "$before" ]; then
    fail "the earlier PIREP's module row changed"
fi
if [ "$(sql "SELECT \`load\`, distance, aircraft, source FROM phpvms_pireps WHERE pirepid = $full_pirep")" != "$before_pirep" ]; then
    fail "the earlier PIREP changed: $(sql "SELECT \`load\`, distance, aircraft, source FROM phpvms_pireps WHERE pirepid = $full_pirep")"
fi
if [ "$(sql "SELECT COUNT(*) FROM smartCARS3_FlightData WHERE pirepID = $full_pirep")" != 0 ]; then
    fail "the duplicate filing wrote its flight data onto the earlier PIREP"
fi

check "block times with off after on are both stored as NULL"
pf_age_pireps
bid=$(pf_book 1 2)
request POST flights/complete "$(pf_complete_body "$bid" '{"score": 90, "blockOffTime": "2026-12-01T12:00:00Z", "blockOnTime": "2026-12-01T11:00:00Z"}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(sql "SELECT IFNULL(blockOffTime, 'NULL'), IFNULL(blockOnTime, 'NULL'), score FROM smartCARS3_PirepData WHERE pirepID = $pirep")" != "$(printf 'NULL\tNULL\t90')" ]; then
    fail "the module row holds $(sql "SELECT blockOffTime, blockOnTime, score FROM smartCARS3_PirepData WHERE pirepID = $pirep")"
fi

check "a smartCARS 4 filing without passengers or cargo files the load phpVMS computes"
load=$(pf_pirep "$pirep" '`load`')
if [ "$load" = 5000 ] || [ "$load" -lt 1 ] || [ "$load" -gt 162 ]; then
    fail "the load is $load, expected phpVMS's load factor of aircraft 1 (at most 162 seats)"
fi

check "a smartCARS 3 filing without passengers or cargo files remainingLoad"
pf_age_pireps
bid=$(pf_book 1 1)
request POST flights/complete "$(pf_complete_body "$bid")" "$session" "$SC3_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" '`load`')" != 5000 ]; then
    fail "the load is $(pf_pirep "$pirep" '`load`'), expected 5000"
fi
if [ "$(pf_pirep "$pirep" source)" != 'smartCARS 3' ]; then
    fail "the source is $(pf_pirep "$pirep" source), expected smartCARS 3"
fi

check "a filing with no User-Agent names smartCARS 3"
pf_age_pireps
bid=$(pf_book 1 2)
request POST flights/complete "$(pf_complete_body "$bid")" "$session" "$NO_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" source)" != 'smartCARS 3' ]; then
    fail "the source is $(pf_pirep "$pirep" source), expected smartCARS 3"
fi

check "a User-Agent with a long comment files a source of at most 25 characters"
pf_age_pireps
bid=$(pf_book 1 1)
request POST flights/complete "$(pf_complete_body "$bid")" "$session" "$SC4_LONG_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
source=$(pf_pirep "$pirep" source)
case "$source" in
    'smartCARS 4 ('*')') ;;
    *) fail "the source is '$source', expected smartCARS 4 (<comment>)" ;;
esac
if [ "${#source}" -gt 25 ]; then
    fail "the source '$source' is longer than 25 characters"
fi

check "cargo sent on a cargo flight is filed as the load in the airline's cargo unit"
set_config CARGO_UNITS "'kg'"
pf_age_pireps
bid=$(pf_book 1 7)
request POST flights/complete "$(pf_complete_body "$bid" '{"aircraft": 3, "cargo": 2204.62, "passengers": 5}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" '`load`')" != 1000 ]; then
    fail "the load is $(pf_pirep "$pirep" '`load`'), expected 1000 (kg)"
fi
if [ "$(sql "SELECT cargo, passengers FROM smartCARS3_PirepData WHERE pirepID = $pirep")" != "$(printf '2204.62\t5')" ]; then
    fail "the module row holds $(sql "SELECT cargo, passengers FROM smartCARS3_PirepData WHERE pirepID = $pirep"), expected the lbs sent"
fi
clear_config

check "distanceFlown is filed in the airline's unit"
set_config UNITS "'km'"
pf_age_pireps
bid=$(pf_book 1 1)
request POST flights/complete "$(pf_complete_body "$bid" '{"distanceFlown": 1000}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" distance)" != 1852 ]; then
    fail "the distance is $(pf_pirep "$pirep" distance), expected 1852"
fi
clear_config

check "an aircraft above the pilot's rank is not filed, the booking's aircraft is"
pf_age_pireps
bid=$(pf_book 1 2)
request POST flights/complete "$(pf_complete_body "$bid" '{"aircraft": 3}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" aircraft)" != 1 ]; then
    fail "the aircraft is $(pf_pirep "$pirep" aircraft), expected 1"
fi

check "a disabled or unknown aircraft is not filed, the aircraft booked with the bid is"
pf_age_pireps
bid=$(pf_book 1 1)
sql "INSERT INTO smartCARS3_BidAircraft (bidID, aircraftID) VALUES ($bid, 3)"
request POST flights/complete "$(pf_complete_body "$bid" '{"aircraft": 2}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" aircraft)" != 3 ]; then
    fail "the aircraft is $(pf_pirep "$pirep" aircraft), expected the booked 3"
fi
pf_age_pireps
bid=$(pf_book 1 2)
request POST flights/complete "$(pf_complete_body "$bid" '{"aircraft": 99}')" "$session" "$SC4_AGENT"
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" aircraft)" != 1 ]; then
    fail "the aircraft is $(pf_pirep "$pirep" aircraft), expected 1"
fi

check "without RESTRICT_AIRCRAFT_RANKS an aircraft above the pilot's rank is filed"
set_config RESTRICT_AIRCRAFT_RANKS false
pf_age_pireps
bid=$(pf_book 1 1)
request POST flights/complete "$(pf_complete_body "$bid" '{"aircraft": 3}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" aircraft)" != 3 ]; then
    fail "the aircraft is $(pf_pirep "$pirep" aircraft), expected 3"
fi
clear_config

check "passengers sent on a charter flight are filed as the PIREP's load"
pf_age_pireps
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES (51, 'VMS', '900', 'KJFK', 'KPHL', '', '', '1', '12000', 82, '07:00', '07:55', 0.55, '0123456', 120, 'H', '', 1)"
bid=$(pf_book 1 51)
request POST flights/complete "$(pf_complete_body "$bid" '{"passengers": 42}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" '`load`')" != 42 ]; then
    fail "the load is $(pf_pirep "$pirep" '`load`'), expected 42"
fi

check "a value its column cannot hold is stored as NULL and the rest of the row is kept"
pf_age_pireps
bid=$(pf_book 1 1)
long_network=$(printf 'N%.0s' $(seq 1 33))
out_of_range=$(jq -nc --arg network "$long_network" '{score: 70, cruiseLevel: 1e12, blockFuel: 1e39, zfw: 120000, blockTime: 1e12, passengers: 1e12, cargo: 1e39, blockOffTime: "0999-01-01T00:00:00Z", blockOnTime: "2026-12-01T11:00:00Z", network: $network, simVersion: "MSFS \ud83d\ude80", distanceFlown: 100000}')
request POST flights/complete "$(pf_complete_body "$bid" "$out_of_range")" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
row=$(sql "SELECT score, IFNULL(cruiseLevel, 'NULL'), IFNULL(blockFuel, 'NULL'), zfw, IFNULL(blockOffTime, 'NULL'), blockOnTime, IFNULL(blockTime, 'NULL'), IFNULL(passengers, 'NULL'), IFNULL(cargo, 'NULL'), IFNULL(network, 'NULL'), IFNULL(simVersion, 'NULL') FROM smartCARS3_PirepData WHERE pirepID = $pirep")
expected=$(printf '70\tNULL\tNULL\t120000\tNULL\t2026-12-01 11:00:00\tNULL\tNULL\tNULL\tNULL\tNULL')
if [ "$row" != "$expected" ]; then
    fail "the module row is '$row', expected '$expected'"
fi

check "a load or distance phpVMS's columns cannot hold counts as not sent"
load=$(pf_pirep "$pirep" '`load`')
if [ "$load" -lt 1 ] || [ "$load" -gt 162 ]; then
    fail "the load is $load, expected phpVMS's load factor of aircraft 1"
fi
if [ "$(pf_pirep "$pirep" distance)" != 162 ]; then
    fail "the distance is $(pf_pirep "$pirep" distance), expected phpVMS's 162"
fi
pf_age_pireps
bid=$(pf_book 1 7)
request POST flights/complete "$(pf_complete_body "$bid" '{"aircraft": 3, "cargo": 1e12}')" "$session" "$SC3_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
if [ "$(pf_pirep "$pirep" '`load`')" != 5000 ]; then
    fail "the load is $(pf_pirep "$pirep" '`load`'), expected remainingLoad 5000"
fi

check "a block time past year 9999 in UTC and text that is not printable ASCII are stored as NULL"
pf_age_pireps
bid=$(pf_book 1 2)
request POST flights/complete "$(pf_complete_body "$bid" '{"score": 55, "blockOffTime": "2026-12-01T10:00:00Z", "blockOnTime": "9999-12-31T23:00:00-05:00", "network": "\u00dcnet", "simVersion": "MSFS\t2024"}')" "$session" "$SC4_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
row=$(sql "SELECT score, blockOffTime, IFNULL(blockOnTime, 'NULL'), IFNULL(network, 'NULL'), IFNULL(simVersion, 'NULL') FROM smartCARS3_PirepData WHERE pirepID = $pirep")
expected=$(printf '55\t2026-12-01 10:00:00\tNULL\tNULL\tNULL')
if [ "$row" != "$expected" ]; then
    fail "the module row is '$row', expected '$expected'"
fi

check "a smartCARS 3 remainingLoad phpVMS's load column cannot hold counts as not sent"
pf_age_pireps
bid=$(pf_book 1 1)
request POST flights/complete "$(pf_complete_body "$bid" '{"remainingLoad": 1e12}')" "$session" "$SC3_AGENT"
expect_status 200
pirep=$(printf '%s' "$BODY" | jq -r .pirepID)
load=$(pf_pirep "$pirep" '`load`')
if [ "$load" -lt 1 ] || [ "$load" -gt 162 ]; then
    fail "the load is $load, expected phpVMS's load factor of aircraft 1"
fi

check "a module row that cannot be written does not fail the filing"
pf_age_pireps
bid=$(pf_book 1 2)
sql "DROP TABLE smartCARS3_PirepData"
request POST flights/complete "$(pf_complete_body "$bid" '{"score": 70}')" "$session" "$SC4_AGENT"
expect_status 200
expect_json .pirepID "$(sql 'SELECT MAX(pirepid) FROM phpvms_pireps WHERE pilotid = 1')"
expect_json .status pending
sql "DROP TABLE smartCARS3_Schema"

sql "DELETE FROM phpvms_acarsdata"
sql "DELETE FROM phpvms_bids WHERE pilotid = 1"
bid=$(pf_book 1 1)

check "the first flights/update of a flight with an empty phase does not show the previous flight's phase"
sql "INSERT INTO phpvms_acarsdata (pilotid, flightnum, pilotname, aircraft, lat, lng, heading, alt, gs, depicao, depapt, arricao, arrapt, deptime, timeremaining, arrtime, route, route_details, distremain, phasedetail, online, messagelog, lastupdate, client) VALUES (1, 'VMS200', 'Active Pilot', '1', '0', '0', 0, '0', 0, 'KBOS', '', 'KJFK', '', NOW(), '', NOW(), '', '', '', 'Deboarding', '', '', NOW(), 'smartCARS 3')"
request POST flights/update "$(pf_update_body "$bid" '{"phase": ""}')" "$session" "$SC4_AGENT"
expect_status 200
if [ "$(pf_acars phasedetail)" != '' ]; then
    fail "the phase is '$(pf_acars phasedetail)', expected none yet"
fi

check "flights/update with an empty, missing or unknown phase keeps the last phase"
request POST flights/update "$(pf_update_body "$bid" '{"phase": "approach"}')" "$session" "$SC4_AGENT"
request POST flights/update "$(pf_update_body "$bid" '{"phase": ""}')" "$session" "$SC4_AGENT"
expect_status 200
if [ "$(pf_acars phasedetail)" != Approach ]; then
    fail "after an empty phase the phase is '$(pf_acars phasedetail)', expected Approach"
fi
request POST flights/update "$(pf_update_body "$bid" | jq -c 'del(.phase)')" "$session" "$SC4_AGENT"
expect_status 200
if [ "$(pf_acars phasedetail)" != Approach ]; then
    fail "after a missing phase the phase is '$(pf_acars phasedetail)', expected Approach"
fi
request POST flights/update "$(pf_update_body "$bid" '{"phase": "HOLDING_PATTERN"}')" "$session" "$SC4_AGENT"
expect_status 200
if [ "$(pf_acars phasedetail)" != Approach ]; then
    fail "after an unknown phase the phase is '$(pf_acars phasedetail)', expected Approach"
fi

check "flights/update shows the generic phases with smartCARS 3's names"
for pair in 'PRE_FLIGHT:Boarding' 'TAXI_OUT:Taxi' 'TAXI_IN:Taxi to gate' 'COMPLETE:Deboarding' 'take_off:Take off'; do
    request POST flights/update "$(pf_update_body "$bid" "$(jq -nc --arg phase "${pair%%:*}" '{phase: $phase}')")" "$session" "$SC4_AGENT"
    expect_status 200
    if [ "$(pf_acars phasedetail)" != "${pair#*:}" ]; then
        fail "${pair%%:*} shows '$(pf_acars phasedetail)', expected '${pair#*:}'"
    fi
done

check "flights/update while paused shows Paused"
request POST flights/update "$(pf_update_body "$bid" '{"phase": "cruise", "paused": true}')" "$session" "$SC4_AGENT"
expect_status 200
if [ "$(pf_acars phasedetail)" != Paused ]; then
    fail "the phase is '$(pf_acars phasedetail)', expected Paused"
fi
request POST flights/update "$(pf_update_body "$bid" '{"phase": "cruise", "paused": false}')" "$session" "$SC4_AGENT"
if [ "$(pf_acars phasedetail)" != Cruise ]; then
    fail "after the pause the phase is '$(pf_acars phasedetail)', expected Cruise"
fi

check "flights/update stores the remaining distance in the airline's unit"
set_config UNITS "'km'"
request POST flights/update "$(pf_update_body "$bid" '{"distanceRemaining": 1000}')" "$session" "$SC4_AGENT"
expect_status 200
if [ "$(pf_acars distremain)" != 1852 ]; then
    fail "the remaining distance is $(pf_acars distremain), expected 1852"
fi
clear_config

check "flights/update names the client in at most 20 characters"
request POST flights/update "$(pf_update_body "$bid")" "$session" "$SC4_LONG_AGENT"
expect_status 200
client=$(pf_acars client)
case "$client" in
    'smartCARS 4'*) ;;
    *) fail "the client is '$client', expected smartCARS 4..." ;;
esac
if [ "${#client}" -gt 20 ]; then
    fail "the client '$client' is longer than 20 characters"
fi
request POST flights/update "$(pf_update_body "$bid")" "$session" "$NO_AGENT"
if [ "$(pf_acars client)" != 'smartCARS 3' ]; then
    fail "with no User-Agent the client is '$(pf_acars client)', expected smartCARS 3"
fi

check "flights/update refuses a negative ground speed or remaining distance with invalid_request"
request POST flights/update "$(pf_update_body "$bid" '{"groundSpeed": -1}')" "$session"
expect_status 400
expect_json .code invalid_request
request POST flights/update "$(pf_update_body "$bid" '{"distanceRemaining": -1}')" "$session"
expect_status 400
expect_json .code invalid_request

check "flights/update accepts a ground speed of 0 at the gate"
request POST flights/update "$(pf_update_body "$bid" '{"groundSpeed": 0}')" "$session"
expect_status 200
