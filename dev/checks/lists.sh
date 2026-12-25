gzip_hex() {
    printf '%s' "$1" | gzip -c | od -An -v -tx1 | tr -d ' \n'
}

pilot1=$(login 1 password)
pilot7=$(login 7 password)

check "data/airports sends an ETag and answers 304 to the same tag, a W/ form, a list holding it and a compression suffix"
request GET data/airports "" "$pilot1"
expect_status 200
airports_tag=$(response_header ETag)
[ -n "$airports_tag" ] || fail "no ETag on data/airports"
[ "$airports_tag" = "\"$(printf '%s' "$BODY" | sha1sum | cut -d' ' -f1)\"" ] || fail "the ETag $airports_tag is not the sha1 of the body"
request GET data/airports "" "$pilot1" "If-None-Match: $airports_tag"
expect_status 304
expect_empty_body
expect_header ETag "$airports_tag"
request GET data/airports "" "$pilot1" "If-None-Match: W/$airports_tag"
expect_status 304
request GET data/airports "" "$pilot1" "If-None-Match: \"x\", $airports_tag"
expect_status 304
request GET data/airports "" "$pilot1" "If-None-Match: ${airports_tag%\"}-gzip\""
expect_status 304
request GET data/airports "" "$pilot1" "If-None-Match: W/${airports_tag%\"}-br\""
expect_status 304
request GET data/airports "" "$pilot1" "If-None-Match: ${airports_tag%\"}-other\""
expect_status 200
request GET data/airports "" "$pilot1" 'If-None-Match: "stale"'
expect_status 200
expect_header ETag "$airports_tag"
expect_json 'length' 4

check "data/aircraft sends an ETag that depends on the pilot and answers 304 to it"
request GET data/aircraft "" "$pilot1"
expect_status 200
aircraft_tag=$(response_header ETag)
[ -n "$aircraft_tag" ] || fail "no ETag on data/aircraft"
request GET data/aircraft "" "$pilot1" "If-None-Match: $aircraft_tag"
expect_status 304
expect_empty_body
request GET data/aircraft "" "$pilot1" "If-None-Match: W/\"x\", W/$aircraft_tag"
expect_status 304
request GET data/aircraft "" "$pilot1" 'If-None-Match: "stale"'
expect_status 200
expect_header ETag "$aircraft_tag"
sql 'UPDATE phpvms_pilots SET ranklevel = 2 WHERE pilotid = 7'
request GET data/aircraft "" "$pilot7"
expect_status 200
[ "$(response_header ETag)" != "$aircraft_tag" ] || fail "a pilot of a higher rank got the same aircraft ETag"
sql 'UPDATE phpvms_pilots SET ranklevel = 1 WHERE pilotid = 7'

check "data/aircraft marks an aircraft above the pilot's rank as restricted by rank"
request GET data/aircraft "" "$pilot1"
expect_status 200
expect_json '[.[] | select(.id == "3" or .id == 3)][0].restriction' rank
expect_json '[.[] | select(.id == "1" or .id == 1)][0].restriction' null
expect_json '[.[] | select(.serviceCeiling != null)] | length' 0
expect_json '[.[] | select(.id == "1" or .id == 1)][0].name' 'Boeing 737-800'
expect_json '[.[] | select(.id == "1" or .id == 1)][0].registration' N738VM
expect_json '[.[] | select(.id == "1" or .id == 1)][0].maximumCargo | tonumber' 5000

check "data/aircraft restricts nothing when RESTRICT_AIRCRAFT_RANKS is off"
set_config RESTRICT_AIRCRAFT_RANKS false
request GET data/aircraft "" "$pilot1"
expect_status 200
expect_json '[.[] | select(.restriction != null)] | length' 0
clear_config

check "data/aircraft sends cargo in lbs on a kg airline"
set_config CARGO_UNITS "'kg'"
request GET data/aircraft "" "$pilot1"
expect_status 200
expect_json '[.[] | select(.id == "1" or .id == 1)][0].maximumCargo * 1000 | round' 11023100
clear_config

check "pireps/search and pireps/latest send the stored score, null without one or for 0"
sql 'INSERT INTO smartCARS3_PirepData (pirepID, pilotID, score, filedAt) VALUES (1, 1, 87, UNIX_TIMESTAMP())'
request GET pireps/search "" "$pilot1"
expect_status 200
expect_json '.[0].score' 87
request GET pireps/latest "" "$pilot1"
expect_status 200
expect_json '.[0].score' 87
sql 'UPDATE smartCARS3_PirepData SET score = 0 WHERE pirepID = 1'
request GET pireps/search "" "$pilot1"
expect_json '.[0].score' null
request GET pireps/latest "" "$pilot1"
expect_json '.[0].score' null
sql 'DELETE FROM smartCARS3_PirepData'
request GET pireps/search "" "$pilot1"
expect_json '.[0] | has("score")' true
expect_json '.[0].score' null
request GET pireps/latest "" "$pilot1"
expect_json '.[0] | has("score")' true
expect_json '.[0].score' null

check "pireps/search and pireps/latest list only filed PIREPs"
sql "INSERT INTO phpvms_pireps (pirepid, pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, submitdate, modifieddate, accepted, log, \`load\`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata) VALUES (2, 1, 'VMS', '200', 'KBOS', 'KJFK', '', '', '1', '1.15', '01:15:00', 163, -100, DATE_ADD(NOW(), INTERVAL 1 HOUR), NOW(), 3, '', 120, 3500, 150, 18, 0, '', 0, 'smartCARS', 0, '')"
request GET pireps/search "" "$pilot1"
expect_status 200
expect_json 'length' 1
expect_json '.[0].id | tonumber' 1
request GET pireps/latest "" "$pilot1"
expect_status 200
expect_json '.[0].id | tonumber' 1
sql 'DELETE FROM phpvms_pireps WHERE pirepid = 2'

check "pireps/search and pireps/latest send distances in nm on a km airline"
set_config UNITS "'km'"
request GET pireps/search "" "$pilot1"
expect_status 200
expect_json '.[0].distance * 10 | round' 880
request GET pireps/latest "" "$pilot1"
expect_json '.[0].distance * 10 | round' 880
clear_config
request GET pireps/search "" "$pilot1"
expect_json '.[0].distance * 10 | round' 1630

check "pireps/search filters by status, rejected and denied both meaning rejected"
sql "INSERT INTO phpvms_pireps (pirepid, pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, submitdate, modifieddate, accepted, log, \`load\`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata) VALUES (3, 1, 'VMS', '200', 'KBOS', 'KJFK', '', '', '1', '1.15', '01:15:00', 163, -100, NOW(), NOW(), 2, '', 120, 3500, 150, 18, 0, '', 0, 'smartCARS', 0, '')"
for status in rejected Rejected denied; do
    request GET "pireps/search?status=$status" "" "$pilot1"
    expect_status 200
    expect_json '[.[] | .id | tonumber] | join(",")' 3
    expect_json '.[0].status' Rejected
done
request GET 'pireps/search?status=accepted' "" "$pilot1"
expect_status 200
expect_json '[.[] | .id | tonumber] | join(",")' 1
sql 'DELETE FROM phpvms_pireps WHERE pirepid = 3'

check "pireps/search lists every PIREP of the pilot, newest first"
older_pireps=
for number in $(seq 1 150); do
    older_pireps+="${older_pireps:+, }($((1000 + number)), 1, 'VMS', '200', 'KBOS', 'KJFK', '', '', '1', '1.15', '01:15:00', 163, -100, DATE_SUB(NOW(), INTERVAL $number DAY), NOW(), 1, '', 120, 3500, 150, 18, 0, '', 0, 'smartCARS', 0, '')"
done
sql "INSERT INTO phpvms_pireps (pirepid, pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, submitdate, modifieddate, accepted, log, \`load\`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata) VALUES $older_pireps"
request GET pireps/search "" "$pilot1"
expect_status 200
expect_json 'length' 151
expect_json '[.[] | .submitDate] | . == (sort | reverse)' true
sql 'DELETE FROM phpvms_pireps WHERE pirepid > 1000'

check "pireps/search refuses an invalid status with invalid_request"
for status in bogus acceptedx; do
    request GET "pireps/search?status=$status" "" "$pilot1"
    expect_status 400
    expect_json .code invalid_request
done

check "pireps/search refuses an airport filter that is not printable ASCII with invalid_request"
for name in departureAirport arrivalAirport; do
    request GET "pireps/search?$name=KJFK%F0%9F%98%80" "" "$pilot1"
    expect_status 400
    expect_json .code invalid_request
done
request GET 'pireps/search?departureAirport=KJFK' "" "$pilot1"
expect_status 200
expect_json '[.[] | .id | tonumber] | join(",")' 1

check "pireps/details answers flightLog lines from the stored flight data, a * staying in its line"
flight_data='[{"eventId":1,"eventTimestamp":"2026-01-01 12:00:00","eventElapsedTime":0,"eventCondition":null,"message":"Boarding started"},{"eventId":2,"eventTimestamp":"2026-01-01 12:05:00","eventElapsedTime":300,"eventCondition":null,"message":"Comment: rated 5*"}]'
sql "UPDATE phpvms_pireps SET log = 'old line one*old line two' WHERE pirepid = 1"
request GET 'pireps/details?id=1' "" "$pilot1"
expect_status 200
expect_json '.flightLog | length' 2
expect_json '.flightLog[0]' 'old line one'
sql "INSERT INTO smartCARS3_FlightData (pilotID, pirepID, locations, log) VALUES (1, 1, UNHEX('$(gzip_hex '[]')'), UNHEX('$(gzip_hex "$flight_data")'))"
request GET 'pireps/details?id=1' "" "$pilot1"
expect_status 200
expect_json '.flightLog | length' 2
expect_json '.flightLog[0]' '2026-01-01 12:00:00 - Boarding started'
expect_json '.flightLog[1]' '2026-01-01 12:05:00 - Comment: rated 5*'
expect_json '.flightData | length' 2

check "flights/bookings sends distances in nm and alternateAirport null"
request POST flights/book '{"flightID":"1"}' "$pilot1"
expect_status 200
set_config UNITS "'km'"
request GET flights/bookings "" "$pilot1"
expect_status 200
expect_json '.[0].distance * 10 | round' 880
expect_json '.[0] | has("alternateAirport")' true
expect_json '.[0].alternateAirport' null
clear_config
request GET flights/bookings "" "$pilot1"
expect_json '.[0].distance * 10 | round' 1630

check "flights/bookings sends route [] for an empty route and flight times rounded to 2 decimals, like search"
sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 2, NOW()), (1, 4, NOW())"
request GET flights/bookings "" "$pilot1"
expect_status 200
expect_json '.[] | select(.number == "200") | .route | tojson' '[]'
expect_json '.[] | select(.number == "400") | .flightTime' 1.33
expect_json '.[] | select(.number == "400") | .route | tojson' '["MERIT","ROBUC"]'

check "flights/bookings splits a route on any run of whitespace and sends [] for a blank one, like search"
sql "UPDATE phpvms_schedules SET route = '  ' WHERE id = 5"
sql "UPDATE phpvms_schedules SET route = ' MERIT  ROBUC\tDCT ' WHERE id = 6"
sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 5, NOW()), (1, 6, NOW())"
request GET flights/bookings "" "$pilot1"
expect_status 200
expect_json '.[] | select(.number == "500") | .route | tojson' '[]'
expect_json '.[] | select(.number == "600") | .route | tojson' '["MERIT","ROBUC","DCT"]'

check "a charter on a km airline stores its schedule distance in km"
charter_distance() {
    sql "SELECT s.distance FROM phpvms_bids b JOIN phpvms_schedules s ON s.id = b.routeid WHERE b.bidid = '$1'"
}
request POST flights/charter '{"number":"VMS901","departure":"KJFK","arrival":"KBOS","route":["DCT"],"aircraft":1,"cruise":24000,"type":"P","departureTime":"08:00","arrivalTime":"09:15"}' "$pilot7"
expect_status 200
nm_distance=$(charter_distance "$(printf '%s' "$BODY" | jq -r '.bidID')")
set_config UNITS "'km'"
request POST flights/charter '{"number":"VMS902","departure":"KJFK","arrival":"KBOS","route":["DCT"],"aircraft":1,"cruise":24000,"type":"P","departureTime":"08:00","arrivalTime":"09:15"}' "$pilot7"
expect_status 200
km_distance=$(charter_distance "$(printf '%s' "$BODY" | jq -r '.bidID')")
clear_config
awk -v nm="$nm_distance" -v km="$km_distance" 'BEGIN { exit !(nm > 100 && km - nm * 1.852 < 0.5 && nm * 1.852 - km < 0.5) }' \
    || fail "the km charter holds $km_distance, not the $nm_distance nm of the nm charter in km"

check "pilot/login carries the pilot's custom field values as extensions"
request POST 'pilot/login?username=1' '{"password":"password"}'
expect_status 200
expect_json '.extensions.fields["VATSIM ID"]' 1234567
request POST 'pilot/login?username=7' '{"password":"password"}'
expect_status 200
expect_json 'has("extensions")' false

check "data/news sends an empty author as null"
request GET data/news "" "$pilot1"
expect_status 200
expect_json .title Welcome
expect_json .postedBy null

check "data/news with no news sends the four keys as null"
sql 'DELETE FROM phpvms_news'
request GET data/news "" "$pilot1"
expect_status 200
expect_json '[.title, .body, .postedAt, .postedBy] | map(. == null) | all' true
expect_json 'keys | join(",")' body,postedAt,postedBy,title
