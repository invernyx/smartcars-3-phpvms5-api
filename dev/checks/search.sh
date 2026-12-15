ROUTE_ORDER='5,2,1,4,7,8,6'

ids() {
    printf '%s' "$BODY" | jq -r '[.[].id | tostring] | join(",")'
}

expect_ids() {
    local actual
    actual=$(ids)
    if [ "$actual" != "$1" ]; then
        fail "expected flights $1, got ${actual:-<none>}: $BODY"
    fi
}

base64url() {
    printf '%s' "$1" | base64 | tr '+/' '-_' | tr -d '=\n'
}

pilot1=$(login 1 password)

check "search pages in route order with totals and a cursor"
request GET 'flights/search?limit=2' "" "$pilot1"
expect_status 200
expect_ids 5,2
expect_header X-SmartCARS-Total-Flights 7
expect_header X-SmartCARS-Total-Routes 6
cursor=$(response_header X-SmartCARS-Next-Cursor)
[ -n "$cursor" ] || fail "page 1 has no next cursor"
request GET "flights/search?limit=2&cursor=$cursor" "" "$pilot1"
expect_status 200
expect_ids 1,4
expect_header X-SmartCARS-Total-Flights 7

check "search pages walk every enabled flight once, in route order"
walked=
cursor=
pages=0
while [ "$pages" -lt 10 ]; do
    pages=$((pages + 1))
    if [ -n "$cursor" ]; then
        request GET "flights/search?limit=3&cursor=$cursor" "" "$pilot1"
    else
        request GET 'flights/search?limit=3' "" "$pilot1"
    fi
    expect_status 200
    walked="${walked:+$walked,}$(ids)"
    cursor=$(response_header X-SmartCARS-Next-Cursor)
    [ -n "$cursor" ] || break
done
[ "$walked" = "$ROUTE_ORDER" ] || fail "expected $ROUTE_ORDER over the pages, got $walked"
[ "$pages" = 3 ] || fail "expected 3 pages, got $pages"

check "search without a limit answers every flight in route order, the flight shape included"
request GET flights/search "" "$pilot1"
expect_status 200
expect_ids "$ROUTE_ORDER"
expect_header X-SmartCARS-Next-Cursor ""
expect_json '.[] | select(.id == 7) | [.code, .number, .type, .departureAirport, .arrivalAirport, (.route | join(" ")), .aircraft, .flightLevel, .distance, .departureTime, .arrivalTime, .flightTime, (.daysOfWeek | length), .alternateAirport] | map(tostring) | join("|")' 'VMS|700|C|KDCA|KJFK|SWANN|3|28000|185|13:00|15:30|2.5|7|null'

check "an empty search answers both totals as 0 and no cursor"
request GET 'flights/search?departureAirport=KPHL&arrivalAirport=KDCA' "" "$pilot1"
expect_status 200
expect_json length 0
expect_header X-SmartCARS-Total-Flights 0
expect_header X-SmartCARS-Total-Routes 0
expect_header X-SmartCARS-Next-Cursor ""

check "an unknown departure or arrival airport filter is dropped"
request GET 'flights/search?departureAirport=ZZZZ&arrivalAirport=KDCA' "" "$pilot1"
expect_status 200
expect_ids 6

check "a garbage or non-JSON cursor answers 400 Invalid cursor"
request GET 'flights/search?cursor=not*a*cursor' "" "$pilot1"
expect_status 400
expect_json .code invalid_request
expect_json .message 'Invalid cursor'
request GET "flights/search?cursor=$(base64url hello)" "" "$pilot1"
expect_status 400
expect_json .code invalid_request
expect_json .message 'Invalid cursor'
request GET "flights/search?cursor=$(base64url '{"k":"1","d":"KJFK","a":"KBOS","i":"1"}')" "" "$pilot1"
expect_status 400
expect_json .message 'Invalid cursor'

check "flight-time filters are hours against the H.MM flight time"
request GET 'flights/search?minimumFlightTime=2&maximumFlightTime=3' "" "$pilot1"
expect_status 200
expect_ids 7
request GET 'flights/search?maximumFlightTime=1.25' "" "$pilot1"
expect_status 200
expect_ids 5,2,1

check "flight-time filters compare the flight time as sent, in hours rounded to 2 decimals"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES
    (20, 'VMS', '261', 'KDCA', 'KBOS', '', '', '1', '20000', 347, '08:00', '09:01', 1.01, '0123456', 100, 'P', '', 1),
    (21, 'VMS', '262', 'KDCA', 'KBOS', '', '', '1', '20000', 347, '10:00', '11:02', 1.02, '0123456', 100, 'P', '', 1)"
request GET 'flights/search?departureAirport=KDCA&arrivalAirport=KBOS' "" "$pilot1"
expect_json 'map(.flightTime | tostring) | join(",")' '1.02,1.03'
request GET 'flights/search?departureAirport=KDCA&maximumFlightTime=1.01' "" "$pilot1"
expect_status 200
expect_json length 0
request GET 'flights/search?departureAirport=KDCA&maximumFlightTime=1.02' "" "$pilot1"
expect_ids 20
request GET 'flights/search?departureAirport=KDCA&maximumFlightTime=1.03' "" "$pilot1"
expect_ids 20,21
request GET 'flights/search?departureAirport=KDCA&minimumFlightTime=1.03' "" "$pilot1"
expect_ids 7,21
request GET 'flights/search?departureAirport=KDCA&minimumFlightTime=1.04' "" "$pilot1"
expect_ids 7
request POST flights/search/arrivals '{"departureAirports":["KDCA"],"maximumFlightTime":1.02}' "$pilot1"
expect_ids 20
request POST flights/search/arrivals '{"departureAirports":["KDCA"],"minimumFlightTime":1.03}' "$pilot1"
expect_ids 7,21
sql 'DELETE FROM phpvms_schedules WHERE id IN (20, 21)'

check "the aircraft filter matches schedules flown by the same aircraft name"
sql "INSERT INTO phpvms_aircraft (id, icao, name, fullname, registration, downloadlink, imagelink, \`range\`, weight, cruise, maxpax, maxcargo, minrank, ranklevel, enabled) VALUES (4, 'B738', 'B737-800', 'Boeing 737-800', 'N739VM', '', '', '3000', '174200', '450', 162, 5000, 0, 0, 1)"
request GET 'flights/search?aircraft=4' "" "$pilot1"
expect_status 200
expect_ids 5,2,1,4,8,6
request GET 'flights/search?aircraft=3' "" "$pilot1"
expect_ids 7
sql 'DELETE FROM phpvms_aircraft WHERE id = 4'

check "the callsign filter matches the airline code and flight number"
request GET 'flights/search?callsign=vms70' "" "$pilot1"
expect_status 200
expect_ids 7

check "a schedule with an empty route sends route []"
request GET 'flights/search?departureAirport=KBOS&arrivalAirport=KJFK' "" "$pilot1"
expect_status 200
expect_ids 2
expect_json '.[0].route | tojson' '[]'
expect_json '.[0] | has("alternateAirport")' true
expect_json '.[0].alternateAirport' null

check "on a km airline distances are sent and filtered in nm"
set_config UNITS "'km'"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES (9, 'VMS', '900', 'KPHL', 'KDCA', '', '', '1', '30000', 1852, '10:00', '12:00', 2.00, '0123456', 100, 'P', '', 1)"
request GET 'flights/search?departureAirport=KPHL&arrivalAirport=KDCA' "" "$pilot1"
expect_status 200
expect_ids 9
expect_json '.[0].distance | . * 10 | round' 10000
request GET 'flights/search?departureAirport=KPHL&arrivalAirport=KBOS' "" "$pilot1"
expect_json '.[0].distance' 131.2
request GET 'flights/destinations?routes=1&departureAirport=KPHL&arrivalAirport=KBOS' "" "$pilot1"
expect_json '.[0].distance' 131.2
request GET 'flights/search?departureAirport=KPHL&minimumDistance=999' "" "$pilot1"
expect_ids 9
request GET 'flights/search?departureAirport=KPHL&maximumDistance=1000' "" "$pilot1"
expect_ids 9,8
request GET 'flights/search?departureAirport=KPHL&minimumDistance=1001' "" "$pilot1"
expect_json length 0
sql 'DELETE FROM phpvms_schedules WHERE id = 9'
clear_config

check "arrivals without departureAirports answers 400 invalid_request"
request POST flights/search/arrivals '{}' "$pilot1"
expect_status 400
expect_json .code invalid_request
request POST flights/search/arrivals '{"departureAirports":[]}' "$pilot1"
expect_status 400
expect_json .code invalid_request

check "arrivals refuses a departure, arrival or aircraft list over 1000 entries with invalid_request"
long_airports=$(jq -nc '[range(1001) | "K" + (. | tostring)]')
long_aircraft=$(jq -nc '[range(1001)]')
for body in \
    "$(jq -nc --argjson list "$long_airports" '{departureAirports: $list}')" \
    "$(jq -nc --argjson list "$long_airports" '{departureAirports: ["KJFK"], arrivalAirports: $list}')" \
    "$(jq -nc --argjson list "$long_aircraft" '{departureAirports: ["KJFK"], aircraft: $list}')"; do
    request POST flights/search/arrivals "$body" "$pilot1"
    expect_status 400
    expect_json .code invalid_request
done
request POST flights/search/arrivals "$(jq -nc '{departureAirports: (["KJFK"] + [range(999) | "K" + (. | tostring)])}')" "$pilot1"
expect_status 200
expect_header X-SmartCARS-Total-Flights 3

check "arrivals from unknown departures answers [] with totals 0"
request POST flights/search/arrivals '{"departureAirports":["ZZZZ"]}' "$pilot1"
expect_status 200
expect_json length 0
expect_header X-SmartCARS-Total-Flights 0
expect_header X-SmartCARS-Total-Routes 0
expect_header X-SmartCARS-Next-Cursor ""

check "arrivals page in route order with totals and a cursor"
request POST flights/search/arrivals '{"departureAirports":["KJFK"],"limit":2}' "$pilot1"
expect_status 200
expect_ids 5,1
expect_header X-SmartCARS-Total-Flights 3
expect_header X-SmartCARS-Total-Routes 2
cursor=$(response_header X-SmartCARS-Next-Cursor)
request POST flights/search/arrivals "$(jq -nc --arg cursor "$cursor" '{departureAirports: ["KJFK"], limit: 2, cursor: $cursor}')" "$pilot1"
expect_status 200
expect_ids 4
expect_header X-SmartCARS-Next-Cursor ""
request POST flights/search/arrivals '{"departureAirports":["KJFK"],"cursor":"bad*"}' "$pilot1"
expect_status 400
expect_json .message 'Invalid cursor'

check "arrivals filter by arrival airports, aircraft and decimal flight time"
request POST flights/search/arrivals '{"departureAirports":["KJFK","KBOS","KDCA"],"arrivalAirports":["KJFK"]}' "$pilot1"
expect_ids 2,7
request POST flights/search/arrivals '{"departureAirports":["KJFK","KBOS","KDCA"],"aircraft":[3]}' "$pilot1"
expect_ids 7
request POST flights/search/arrivals '{"departureAirports":["KJFK","KBOS","KDCA"],"minimumFlightTime":2.4}' "$pilot1"
expect_ids 7
request POST flights/search/arrivals '{"departureAirports":["KJFK"],"arrivalAirports":["ZZZZ"]}' "$pilot1"
expect_json length 0
expect_header X-SmartCARS-Total-Flights 0

check "perArrivalLimit keeps that many flights per arrival in route order, with no cursor"
request POST flights/search/arrivals '{"departureAirports":["KJFK","KBOS"],"perArrivalLimit":1}' "$pilot1"
expect_status 200
expect_ids 5,2,1,6
expect_header X-SmartCARS-Next-Cursor ""
request POST flights/search/arrivals '{"departureAirports":["KJFK","KBOS"],"perArrivalLimit":2,"limit":3}' "$pilot1"
expect_ids 5,2,1

check "destinations without a departure answers 400 departure is required"
request GET flights/destinations "" "$pilot1"
expect_status 400
expect_json .code invalid_request
expect_json .message 'departure is required'

check "destinations of an unknown departure answers []"
request GET 'flights/destinations?departure=ZZZZ' "" "$pilot1"
expect_status 200
expect_json length 0

check "the route form answers the routes in route order with times in hours and the routes total"
request GET 'flights/destinations?routes=1' "" "$pilot1"
expect_status 200
expect_header X-SmartCARS-Total-Routes 6
expect_json '[.[] | .departure + "-" + .arrival] | join(",")' 'KJFK-KPHL,KBOS-KJFK,KJFK-KBOS,KDCA-KJFK,KPHL-KBOS,KBOS-KDCA'
expect_json '.[] | select(.departure == "KJFK" and .arrival == "KBOS") | [.flights, .distance, .minimumFlightTime, .maximumFlightTime] | map(tostring) | join("|")' '2|163|1.25|1.33'
request GET 'flights/destinations?routes=true&departureAirport=KDCA' "" "$pilot1"
expect_status 200
expect_header X-SmartCARS-Total-Routes 1
expect_json '.[0] | [.departure, .arrival, .flights, .distance, .minimumFlightTime, .maximumFlightTime] | map(tostring) | join("|")' 'KDCA|KJFK|1|185|2.5|2.5'

check "destinations of a departure count enabled flights, most first, then by ICAO"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES
    (10, 'VMS', '501', 'KJFK', 'KPHL', '', '', '1', '12000', 82, '08:00', '08:55', 0.55, '0123456', 120, 'P', '', 1),
    (11, 'VMS', '502', 'KJFK', 'KPHL', '', '', '1', '12000', 82, '09:00', '09:55', 0.55, '0123456', 120, 'P', '', 1),
    (12, 'VMS', '901', 'KJFK', 'KDCA', '', '', '1', '30000', 185, '10:00', '11:30', 1.30, '0123456', 120, 'P', '', 1),
    (13, 'VMS', '902', 'KJFK', 'KDCA', '', '', '1', '30000', 185, '12:00', '13:30', 1.30, '0123456', 120, 'P', '', 1),
    (14, 'VMS', '903', 'KJFK', 'KDCA', '', '', '1', '30000', 185, '14:00', '15:30', 1.30, '0123456', 120, 'P', '', 0),
    (15, 'VMS', '904', 'KJFK', 'KJFK', '', '', '1', '30000', 0, '16:00', '17:00', 1.00, '0123456', 120, 'P', '', 1)"
request GET 'flights/destinations?departure=kjfk' "" "$pilot1"
expect_status 200
expect_json 'map(.icao + ":" + (.flights | tostring)) | join(",")' 'KPHL:3,KBOS:2,KDCA:2'
sql 'DELETE FROM phpvms_schedules WHERE id BETWEEN 10 AND 15'

check "a flight to an airport without coordinates sorts after every located route"
sql "INSERT INTO phpvms_airports (id, icao, name, country, lat, lng, hub, fuelprice, chartlink) VALUES (5, 'KZZZ', 'No Position', 'USA', 0, 0, 0, 0, '')"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES
    (16, 'VMS', '160', 'KJFK', 'KXXX', '', '', '1', '10000', 10, '08:00', '08:30', 0.30, '0123456', 100, 'P', '', 1),
    (17, 'VMS', '170', 'KJFK', 'KZZZ', '', '', '1', '10000', 10, '08:00', '08:30', 0.30, '0123456', 100, 'P', '', 1)"
request GET 'flights/search?departureAirport=KJFK' "" "$pilot1"
expect_status 200
expect_ids 5,1,4,16,17
sql 'DELETE FROM phpvms_schedules WHERE id IN (16, 17)'
sql 'DELETE FROM phpvms_airports WHERE id = 5'

check "a cursor with a character MySQL cannot take, or a non-numeric id, answers 400 Invalid cursor"
request GET "flights/search?cursor=$(base64url "$(printf '{"k":1,"d":"\xf0\x9f\x98\x80","a":"KBOS","i":"1"}')")" "" "$pilot1"
expect_status 400
expect_json .code invalid_request
expect_json .message 'Invalid cursor'
request GET "flights/search?cursor=$(base64url '{"k":1,"d":"KJFK","a":"KBOS","i":"x1"}')" "" "$pilot1"
expect_status 400
expect_json .code invalid_request
expect_json .message 'Invalid cursor'

check "an emoji airport filter answers like an unknown airport"
request GET 'flights/search?departureAirport=%F0%9F%98%80&arrivalAirport=KDCA' "" "$pilot1"
expect_status 200
expect_ids 6
request POST flights/search/arrivals "$(printf '{"departureAirports":["\xf0\x9f\x98\x80"]}')" "$pilot1"
expect_status 200
expect_json length 0
expect_header X-SmartCARS-Total-Flights 0
request POST flights/search/arrivals "$(printf '{"departureAirports":["KJFK"],"arrivalAirports":["\xf0\x9f\x98\x80"]}')" "$pilot1"
expect_status 200
expect_json length 0
request GET 'flights/destinations?departure=%F0%9F%98%80' "" "$pilot1"
expect_status 200
expect_json length 0

check "an emoji callsign answers an empty page with totals 0"
request GET 'flights/search?callsign=%F0%9F%98%80' "" "$pilot1"
expect_status 200
expect_json length 0
expect_header X-SmartCARS-Total-Flights 0
expect_header X-SmartCARS-Total-Routes 0

check "flight times are sent in hours rounded to 2 decimals"
request GET 'flights/search?departureAirport=KJFK&arrivalAirport=KBOS' "" "$pilot1"
expect_status 200
expect_json '.[] | select(.id == 4) | .flightTime' 1.33

check "perArrivalLimit reads candidates past the first batch"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled)
    SELECT 10000 + n, 'VMS', CONCAT('9', n), 'KJFK', 'KBOS', '', '', '1', '24000', 163, '08:00', '09:15', 1.15, '0123456', 150, 'P', '', 1
    FROM (SELECT e.d * 1000 + a.d * 100 + b.d * 10 + c.d AS n FROM
        (SELECT 0 d UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
        (SELECT 0 d UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) b,
        (SELECT 0 d UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) c,
        (SELECT 0 d UNION SELECT 1 UNION SELECT 2) e) digits WHERE n < 2500"
request POST flights/search/arrivals '{"departureAirports":["KJFK","KBOS"],"perArrivalLimit":1}' "$pilot1"
expect_status 200
expect_ids 5,2,1,6
request POST flights/search/arrivals '{"departureAirports":["KJFK"],"arrivalAirports":["KBOS"],"perArrivalLimit":1000}' "$pilot1"
expect_json length 250
sql 'DELETE FROM phpvms_schedules WHERE id >= 10000'

check "paging continues across a schedule whose airport code holds a dash"
sql "INSERT INTO phpvms_airports (id, icao, name, country, lat, lng, hub, fuelprice, chartlink) VALUES (6, 'X-01', 'Dash Field', 'USA', 41.0, -73.0, 0, 0, '')"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES
    (18, 'VMS', '180', 'X-01', 'KBOS', '', '', '1', '10000', 90, '08:00', '09:00', 1.00, '0123456', 100, 'P', '', 1),
    (19, 'VMS', '190', 'X-01', 'KBOS', '', '', '1', '10000', 90, '10:00', '11:00', 1.00, '0123456', 100, 'P', '', 1)"
request GET 'flights/search?departureAirport=X-01&limit=1' "" "$pilot1"
expect_status 200
expect_ids 18
expect_header X-SmartCARS-Total-Flights 2
cursor=$(response_header X-SmartCARS-Next-Cursor)
request GET "flights/search?departureAirport=X-01&limit=1&cursor=$cursor" "" "$pilot1"
expect_status 200
expect_ids 19
sql 'DELETE FROM phpvms_schedules WHERE id IN (18, 19)'
sql 'DELETE FROM phpvms_airports WHERE id = 6'

check "paging continues across a schedule whose airport code is not ASCII"
sql "INSERT INTO phpvms_schedules (id, code, flightnum, depicao, arricao, route, route_details, aircraft, flightlevel, distance, deptime, arrtime, flighttime, daysofweek, price, flighttype, notes, enabled) VALUES
    (22, 'VMS', '771', CHAR(201, 65, 66, 67 USING latin1), 'KBOS', '', '', '1', '10000', 90, '08:00', '09:00', 1.00, '0123456', 100, 'P', '', 1),
    (23, 'VMS', '772', CHAR(201, 65, 66, 67 USING latin1), 'KBOS', '', '', '1', '10000', 90, '10:00', '11:00', 1.00, '0123456', 100, 'P', '', 1)"
request GET 'flights/search?callsign=VMS77&limit=1' "" "$pilot1"
expect_status 200
expect_ids 22
expect_json '.[0].departureAirport' "$(printf '\xc3\x89ABC')"
cursor=$(response_header X-SmartCARS-Next-Cursor)
request GET "flights/search?callsign=VMS77&limit=1&cursor=$cursor" "" "$pilot1"
expect_status 200
expect_ids 23
sql 'DELETE FROM phpvms_schedules WHERE id IN (22, 23)'
request GET "flights/search?cursor=$(base64url "$(printf '{"k":1,"d":"\xc4\x80ABC","a":"KBOS","i":"1"}')")" "" "$pilot1"
expect_status 400
expect_json .message 'Invalid cursor'
request GET "flights/search?cursor=$(base64url '{"k":1,"d":"KJFKX","a":"KBOS","i":"1"}')" "" "$pilot1"
expect_status 400
expect_json .message 'Invalid cursor'
