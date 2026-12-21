module_columns() {
    sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$1'"
}

check "GET / lists flight-analyses, verified-analyses and divert, and not free-flights by default"
request GET /
expect_status 200
expect_json '.capabilities | join(",")' arrival-search,destination-routes,divert,flight-analyses,flight-destinations,flight-phases,flight-update-batch,smartcars-tokens,verified-analyses

check "GET / lists free-flights while freeFlights is on"
set_module_config "'freeFlights' => true"
request GET /
expect_status 200
expect_json '.capabilities | index("free-flights") != null' true
expect_json '.capabilities | index("divert") != null' true

check "GET / leaves divert out while diversions is off"
set_module_config "'diversions' => false"
request GET /
expect_status 200
expect_json '.capabilities | index("divert") != null' false
expect_json '.capabilities | index("flight-analyses") != null' true
clear_module_config

check "A module request moves a version 4 install to the current version with the flight tables and columns"
session=$(login 1 password)
sql 'DROP TABLE IF EXISTS smartCARS3_Flights, smartCARS3_FlightAnalyses'
sql 'ALTER TABLE smartCARS3_PirepData DROP COLUMN trackingID, DROP COLUMN plannedArrival'
sql 'ALTER TABLE smartCARS3_OngoingFlights DROP COLUMN uuid'
sql 'UPDATE smartCARS3_Schema SET version = 4'
request GET data/news "" "$session"
expect_status 200
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 12 ] || fail "smartCARS3_Schema does not hold 12"
[ "$(module_columns smartCARS3_Flights)" = uuid,pilotID,bidID,kind,code,flightnum,depicao,arricao,aircraftID,route,cruise,diversion,state,pirepID,createdAt,updatedAt,filingAfterPirepID,filingRouteID,filingBeforePirepID,filingCode,filingFlightnum,filingDepicao,filingArricao,filingPlannedArrival,filingBids ] || fail "smartCARS3_Flights columns: $(module_columns smartCARS3_Flights)"
[ "$(module_columns smartCARS3_FlightAnalyses)" = pirepID,pilotID,formatVersion,touchdownRateFpm,landingGrade,flightScore,landingAnalysis,flightScoreData,approachTrail,takeoffAnalysis,takeoffTrail,debrief,signedLandingAnalysis,signedTakeoffAnalysis,landingVerified,takeoffVerified,updatedAt ] || fail "smartCARS3_FlightAnalyses columns: $(module_columns smartCARS3_FlightAnalyses)"
[ "$(module_columns smartCARS3_PirepData)" = pirepID,pilotID,score,cruiseLevel,blockFuel,zfw,blockOffTime,blockOnTime,blockTime,passengers,cargo,network,simVersion,filedAt,trackingID,plannedArrival ] || fail "smartCARS3_PirepData columns: $(module_columns smartCARS3_PirepData)"
[ "$(sql "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND COLUMN_NAME = 'uuid' AND IS_NULLABLE = 'YES'")" = 1 ] || fail "smartCARS3_OngoingFlights has no nullable uuid column"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Flights' AND INDEX_NAME = 'flightPilotState'")" = pilotID,state ] || fail "smartCARS3_Flights has no (pilotID, state) index"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_PirepData' AND INDEX_NAME = 'pirepDataTrackingId'")" = trackingID ] || fail "smartCARS3_PirepData has no trackingID index"

check "A module request widens a version 7 install's flight data columns to MEDIUMBLOB and keeps its rows"
session=$(login 1 password)
sql "ALTER TABLE smartCARS3_FlightData MODIFY locations BLOB NOT NULL, MODIFY log BLOB NOT NULL"
sql "INSERT INTO smartCARS3_FlightData (pilotID, pirepID, locations, log) VALUES (1, 1, 'kept locations', 'kept log')"
sql 'UPDATE smartCARS3_Schema SET version = 7'
request GET data/news "" "$session"
expect_status 200
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 12 ] || fail "smartCARS3_Schema does not hold 12"
[ "$(sql "SELECT GROUP_CONCAT(DATA_TYPE ORDER BY COLUMN_NAME) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_FlightData' AND COLUMN_NAME IN ('locations', 'log')")" = mediumblob,mediumblob ] || fail "the flight data columns are not MEDIUMBLOB"
[ "$(sql "SELECT CONCAT(locations, ' ', log) FROM smartCARS3_FlightData WHERE pilotID = 1 AND pirepID = 1")" = "kept locations kept log" ] || fail "the stored flight data changed"
sql "DELETE FROM smartCARS3_FlightData WHERE pilotID = 1 AND pirepID = 1"

check "A module request gives a version 9 install's flight rows the unconfirmed filing columns and state and keeps its rows"
session=$(login 1 password)
sql "ALTER TABLE smartCARS3_Flights DROP COLUMN filingAfterPirepID, DROP COLUMN filingRouteID, DROP COLUMN filingBeforePirepID, DROP COLUMN filingCode, DROP COLUMN filingFlightnum, DROP COLUMN filingDepicao, DROP COLUMN filingArricao, DROP COLUMN filingPlannedArrival, DROP COLUMN filingBids, MODIFY state VARCHAR(10) NOT NULL DEFAULT 'open'"
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, bidID, kind, state, createdAt, updatedAt) VALUES ('keptschema9', 1, 41, 'booked', 'open', UNIX_TIMESTAMP(), UNIX_TIMESTAMP())"
sql 'UPDATE smartCARS3_Schema SET version = 9'
request GET data/news "" "$session"
expect_status 200
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 12 ] || fail "smartCARS3_Schema does not hold 12"
[ "$(sql "SELECT GROUP_CONCAT(CONCAT(COLUMN_NAME, ':', DATA_TYPE, ':', IS_NULLABLE) ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Flights' AND COLUMN_NAME LIKE 'filing%'")" = filingAfterPirepID:int:YES,filingRouteID:int:YES,filingBeforePirepID:int:YES,filingCode:varchar:YES,filingFlightnum:varchar:YES,filingDepicao:varchar:YES,filingArricao:varchar:YES,filingPlannedArrival:varchar:YES,filingBids:text:YES ] || fail "smartCARS3_Flights has no nullable unconfirmed filing columns"
[ "$(sql "SELECT CHARACTER_MAXIMUM_LENGTH FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Flights' AND COLUMN_NAME = 'state'")" = 16 ] || fail "smartCARS3_Flights.state cannot hold unconfirmed"
[ "$(sql "SELECT CONCAT(bidID, ':', state) FROM smartCARS3_Flights WHERE uuid = 'keptschema9'")" = 41:open ] || fail "the flight row changed"
sql "DELETE FROM smartCARS3_Flights WHERE uuid = 'keptschema9'"

check "A module request gives a version 10 install's flight rows the later filing columns and keeps its rows"
session=$(login 1 password)
sql "ALTER TABLE smartCARS3_Flights DROP COLUMN filingBeforePirepID, DROP COLUMN filingCode, DROP COLUMN filingFlightnum, DROP COLUMN filingDepicao, DROP COLUMN filingArricao, DROP COLUMN filingPlannedArrival, DROP COLUMN filingBids"
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, bidID, kind, state, filingAfterPirepID, filingRouteID, createdAt, updatedAt) VALUES ('keptschema10', 1, 42, 'booked', 'unconfirmed', 1, 2, UNIX_TIMESTAMP(), UNIX_TIMESTAMP())"
sql 'UPDATE smartCARS3_Schema SET version = 10'
request GET data/news "" "$session"
expect_status 200
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 12 ] || fail "smartCARS3_Schema does not hold 12"
[ "$(module_columns smartCARS3_Flights)" = uuid,pilotID,bidID,kind,code,flightnum,depicao,arricao,aircraftID,route,cruise,diversion,state,pirepID,createdAt,updatedAt,filingAfterPirepID,filingRouteID,filingBeforePirepID,filingCode,filingFlightnum,filingDepicao,filingArricao,filingPlannedArrival,filingBids ] || fail "smartCARS3_Flights columns: $(module_columns smartCARS3_Flights)"
[ "$(sql "SELECT CONCAT(bidID, ':', state, ':', filingAfterPirepID, ':', filingRouteID) FROM smartCARS3_Flights WHERE uuid = 'keptschema10'")" = 42:unconfirmed:1:2 ] || fail "the flight row changed"
sql "DELETE FROM smartCARS3_Flights WHERE uuid = 'keptschema10'"

check "A module request gives a version 11 install's positions a key of their own and keeps its rows"
session=$(login 1 password)
sql 'DROP TABLE smartCARS3_OngoingFlights'
sql 'CREATE TABLE smartCARS3_OngoingFlights (timestamp TIMESTAMP DEFAULT NOW() NOT NULL, pilotID INT(11) NOT NULL, bidID INT(11) NOT NULL, heading FLOAT NOT NULL, latitude FLOAT NOT NULL, longitude FLOAT NOT NULL, uuid VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL, PRIMARY KEY (timestamp, pilotID, bidID), INDEX ongoingFlightUuid (uuid))'
sql "INSERT INTO smartCARS3_OngoingFlights (timestamp, pilotID, bidID, heading, latitude, longitude, uuid) VALUES ('2026-01-01 10:00:00', 1, 43, 90, 41.5, -72, 'keptschema11'), ('2026-01-01 10:00:01', 1, 43, 91, 41.6, -72.1, NULL)"
sql 'UPDATE smartCARS3_Schema SET version = 11'
request GET data/news "" "$session"
expect_status 200
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 12 ] || fail "smartCARS3_Schema does not hold 12"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND INDEX_NAME = 'PRIMARY'")" = id ] || fail "smartCARS3_OngoingFlights is not keyed by id"
[ "$(sql "SELECT EXTRA FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND COLUMN_NAME = 'id'")" = auto_increment ] || fail "smartCARS3_OngoingFlights.id is not auto_increment"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND INDEX_NAME = 'ongoingFlightBid'")" = pilotID,bidID ] || fail "smartCARS3_OngoingFlights has no (pilotID, bidID) index"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND INDEX_NAME = 'ongoingFlightTime'")" = timestamp ] || fail "smartCARS3_OngoingFlights has no timestamp index, which the clean-up of stale positions reads"
[ "$(sql "SELECT GROUP_CONCAT(CONCAT(timestamp, ':', bidID, ':', heading, ':', IFNULL(uuid, 'null')) ORDER BY timestamp) FROM smartCARS3_OngoingFlights WHERE pilotID = 1")" = "2026-01-01 10:00:00:43:90:keptschema11,2026-01-01 10:00:01:43:91:null" ] || fail "the positions changed: $(sql "SELECT GROUP_CONCAT(CONCAT(timestamp, ':', bidID, ':', heading, ':', IFNULL(uuid, 'null'))) FROM smartCARS3_OngoingFlights")"
request GET data/news "" "$session"
expect_status 200
[ "$(sql 'SELECT COUNT(*) FROM smartCARS3_OngoingFlights WHERE pilotID = 1')" = 2 ] || fail "a second request changed the positions"
sql 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = 1'

check "A first module request creates the positions keyed by id"
sql 'DROP TABLE smartCARS3_OngoingFlights'
sql 'UPDATE smartCARS3_Schema SET version = 11'
request GET data/news "" "$session"
expect_status 200
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND INDEX_NAME = 'PRIMARY'")" = id ] || fail "smartCARS3_OngoingFlights is not keyed by id"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_OngoingFlights' AND INDEX_NAME = 'ongoingFlightBid'")" = pilotID,bidID ] || fail "smartCARS3_OngoingFlights has no (pilotID, bidID) index"

SCHEMA_LOCK_SQL="CONCAT('smartcars_', LEFT(MD5(DATABASE()), 8), '_schema')"

# Holds the schema lock on a connection of its own, released by KILL $lock_holder_id; the holder in its SLEEP and
# owning the lock proves GET_LOCK answered 1.
hold_schema_lock() {
    "${MYSQL[@]}" -N -B -e "SELECT GET_LOCK($SCHEMA_LOCK_SQL, 0); SELECT SLEEP(30);" > /dev/null 2>&1 &
    lock_holder=$!
    lock_holder_id=
    wait_for_sql "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE ID = IS_USED_LOCK($SCHEMA_LOCK_SQL) AND INFO LIKE 'SELECT SLEEP(%'" "the helper never held the schema lock" || return 1
    lock_holder_id=$(sql "SELECT IS_USED_LOCK($SCHEMA_LOCK_SQL)")
}

release_schema_lock() {
    [ -n "$lock_holder_id" ] && sql "KILL $lock_holder_id"
    wait "$lock_holder" 2> /dev/null
}

flight_data_types() {
    sql "SELECT GROUP_CONCAT(DATA_TYPE ORDER BY COLUMN_NAME) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_FlightData' AND COLUMN_NAME IN ('locations', 'log')"
}

check "A module request answers 503 at once and changes no table while another request holds the schema step"
session=$(login 1 password)
sql "ALTER TABLE smartCARS3_FlightData MODIFY locations BLOB NOT NULL, MODIFY log BLOB NOT NULL"
sql 'UPDATE smartCARS3_Schema SET version = 7'
hold_schema_lock
started=$(date +%s)
request GET data/news "" "$session"
waited=$(($(date +%s) - started))
release_schema_lock
expect_status 503
expect_header Retry-After 30
[ "$waited" -le 6 ] || fail "the 503 took $waited s"
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 7 ] || fail "smartCARS3_Schema changed while the step was held"
[ "$(flight_data_types)" = blob,blob ] || fail "the flight data columns changed while the step was held: $(flight_data_types)"
request GET data/news "" "$session"
expect_status 200
[ "$(flight_data_types)" = mediumblob,mediumblob ] || fail "the next request did not widen the flight data columns"

check "A request that waited for the schema step reads the version again and skips a step another request finished"
session=$(login 1 password)
sql "ALTER TABLE smartCARS3_FlightData MODIFY locations BLOB NOT NULL, MODIFY log BLOB NOT NULL"
sql 'UPDATE smartCARS3_Schema SET version = 7'
hold_schema_lock
waiter_status=$(mktemp)
curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $session" "$MODULE_URL/data/news" > "$waiter_status" &
waiter=$!
wait_for_sql "SELECT COUNT(*) >= 1 FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT GET_LOCK%' AND STATE = 'User lock'" "the request never waited on the schema lock" 25
sql 'UPDATE smartCARS3_Schema SET version = 12'
release_schema_lock
wait "$waiter"
[ "$(cat "$waiter_status")" = 200 ] || fail "the waiting request answered $(cat "$waiter_status")"
rm -f "$waiter_status"
[ "$(flight_data_types)" = blob,blob ] || fail "the waiting request ran the step again: $(flight_data_types)"
sql "ALTER TABLE smartCARS3_FlightData MODIFY locations MEDIUMBLOB NOT NULL, MODIFY log MEDIUMBLOB NOT NULL"

check "flights/start answers the tracking id of a new open booked flight row"
session=$(login 1 password)
sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 1, NOW())"
bid_id=$(sql "SELECT MAX(bidid) FROM phpvms_bids WHERE pilotid = 1")
request POST flights/start "{\"bidID\":$bid_id}" "$session"
expect_status 200
tracking_id=$(printf '%s' "$BODY" | jq -r '.trackingID')
if ! printf '%s' "$tracking_id" | grep -Eq '^[0-9a-zA-Z]{12}$'; then
    fail "trackingID is not 12 alphanumeric characters: $tracking_id"
fi
row=$(sql "SELECT pilotID, bidID, kind, state, pirepID IS NULL, diversion IS NULL FROM smartCARS3_Flights WHERE uuid = '$tracking_id'")
[ "$row" = "$(printf '1\t%s\tbooked\topen\t1\t1' "$bid_id")" ] || fail "unexpected flight row: $row"
request POST flights/start "{\"bidID\":$bid_id}" "$session"
expect_status 200
second_id=$(printf '%s' "$BODY" | jq -r '.trackingID')
[ "$second_id" != "$tracking_id" ] || fail "a second start answered the same tracking id"
[ "$(sql "SELECT COUNT(*) FROM smartCARS3_Flights WHERE bidID = $bid_id")" = 2 ] || fail "a second start did not write its own row"

check "flights/start drops abandoned open rows, old filed and cancelled rows and old unconfirmed rows whose booking is gone or holds another schedule, and keeps an unconfirmed row while its booking is there"
session=$(login 1 password)
sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 2, NOW())"
bid_id=$(sql "SELECT MAX(bidid) FROM phpvms_bids WHERE pilotid = 1")
sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 4, NOW())"
held_bid=$(sql "SELECT MAX(bidid) FROM phpvms_bids WHERE pilotid = 1")
now=$(date +%s)
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, bidID, kind, state, createdAt, updatedAt) VALUES
    ('stale-open', 1, $bid_id, 'booked', 'open', $((now - 200000)), $((now - 49 * 3600))),
    ('fresh-open', 1, $bid_id, 'booked', 'open', $((now - 200000)), $((now - 47 * 3600))),
    ('old-unconfirmed', 1, 4243, 'booked', 'unconfirmed', $((now - 900000)), $((now - 8 * 86400))),
    ('free-unconfirmed', 1, NULL, 'free', 'unconfirmed', $((now - 900000)), $((now - 8 * 86400))),
    ('held-unconfirmed', 1, $held_bid, 'booked', 'unconfirmed', $((now - 900000)), $((now - 8 * 86400))),
    ('reused-unconfirmed', 1, $bid_id, 'booked', 'unconfirmed', $((now - 900000)), $((now - 8 * 86400))),
    ('kept-unconfirmed', 1, 4242, 'booked', 'unconfirmed', $((now - 900000)), $((now - 6 * 86400))),
    ('old-filed', 1, $bid_id, 'booked', 'filed', $((now - 900000)), $((now - 8 * 86400))),
    ('new-filed', 1, $bid_id, 'booked', 'filed', $((now - 900000)), $((now - 6 * 86400))),
    ('old-cancelled', 7, NULL, 'free', 'cancelled', $((now - 900000)), $((now - 8 * 86400)))"
# Each unconfirmed row filed its booking's schedule; reused-unconfirmed filed schedule 1 under an id now booking schedule 2.
sql "UPDATE smartCARS3_Flights SET filingRouteID = 2 WHERE uuid = 'old-unconfirmed'"
sql "UPDATE smartCARS3_Flights SET filingRouteID = 4 WHERE uuid IN ('held-unconfirmed', 'kept-unconfirmed')"
sql "UPDATE smartCARS3_Flights SET filingRouteID = 1 WHERE uuid = 'reused-unconfirmed'"
request POST flights/start "{\"bidID\":$bid_id}" "$session"
expect_status 200
left=$(sql "SELECT GROUP_CONCAT(uuid ORDER BY uuid) FROM smartCARS3_Flights WHERE uuid IN ('stale-open', 'fresh-open', 'old-unconfirmed', 'free-unconfirmed', 'held-unconfirmed', 'reused-unconfirmed', 'kept-unconfirmed', 'old-filed', 'new-filed', 'old-cancelled')")
[ "$left" = fresh-open,held-unconfirmed,kept-unconfirmed,new-filed ] || fail "expected fresh-open,held-unconfirmed,kept-unconfirmed,new-filed to remain, got $left"
request POST flights/start "{\"bidID\":$held_bid}" "$session"
expect_status 409
expect_json .code pirep_unconfirmed

check "flights/start of a booking whose id an earlier booking of another schedule held is not refused for that booking's unconfirmed flight"
session=$(login 1 password)
sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 2, NOW())"
reused_bid=$(sql "SELECT MAX(bidid) FROM phpvms_bids WHERE pilotid = 1")
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, bidID, kind, state, filingRouteID, createdAt, updatedAt) VALUES ('earlier-booking', 1, $reused_bid, 'booked', 'unconfirmed', 1, UNIX_TIMESTAMP(), UNIX_TIMESTAMP())"
request POST flights/start "{\"bidID\":$reused_bid}" "$session"
expect_status 200
[ "$(sql "SELECT state FROM smartCARS3_Flights WHERE uuid = 'earlier-booking'")" = unconfirmed ] || fail "the earlier booking's flight changed"

check "flights/start answers 500 when the flight row cannot be written"
session=$(login 1 password)
sql "INSERT INTO phpvms_bids (pilotid, routeid, dateadded) VALUES (1, 4, NOW())"
bid_id=$(sql "SELECT MAX(bidid) FROM phpvms_bids WHERE pilotid = 1")
# Only the insert fails: the start reads the table first, for an unconfirmed flight on the booking.
sql "CREATE TRIGGER smartcars_check_refuse_flight_row BEFORE INSERT ON smartCARS3_Flights FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused by the check'"
request POST flights/start "{\"bidID\":$bid_id}" "$session"
sql "DROP TRIGGER smartcars_check_refuse_flight_row"
expect_status 500
expect_log "the flight row for pilot 1 could not be written: PDOException: SQLSTATE[45000]"

check "flights/divert answers 500 and logs the database error when the flight row cannot be read"
session=$(login 1 password)
sql 'RENAME TABLE smartCARS3_Flights TO smartCARS3_FlightsAway'
request POST flights/divert '{"uuid":"unreadable1"}' "$session"
sql 'RENAME TABLE smartCARS3_FlightsAway TO smartCARS3_Flights'
expect_status 500
expect_log "the flight row of pilot 1 could not be read: PDOException: SQLSTATE[42S02]"

check "The four new routes are whitelisted and need a session"
for route in flights/free/start flights/divert pireps/analyses pireps/analyses/search; do
    request POST "$route" '{}'
    if [ "$STATUS" != 401 ]; then
        fail "$route answered $STATUS, expected 401: $BODY"
    fi
done

check "aircraftName detailed in smartcars-config.php adds the registration to data/aircraft names"
session=$(login 1 password)
request GET data/aircraft "" "$session"
expect_status 200
plain_name=$(printf '%s' "$BODY" | jq -r '.[] | select((.id | tostring) == "1") | .name')
registration=$(printf '%s' "$BODY" | jq -r '.[] | select((.id | tostring) == "1") | .registration')
set_module_config "'aircraftName' => 'detailed'"
request GET data/aircraft "" "$session"
expect_status 200
expect_json '.[] | select((.id | tostring) == "1") | .name' "$plain_name ($registration)"
clear_module_config
request GET data/aircraft "" "$session"
expect_json '.[] | select((.id | tostring) == "1") | .name' "$plain_name"

check "Tracking ids are stored ascii_bin, so a case variant of a uuid is another flight"
session=$(login 1 password)
request GET data/news "" "$session"
for column in smartCARS3_Flights.uuid smartCARS3_PirepData.trackingID smartCARS3_OngoingFlights.uuid; do
    collation=$(sql "SELECT COLLATION_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '${column%%.*}' AND COLUMN_NAME = '${column#*.}'")
    [ "$collation" = ascii_bin ] || fail "$column has collation $collation, expected ascii_bin"
done
now=$(date +%s)
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, kind, state, createdAt, updatedAt) VALUES ('caseCheckA1', 1, 'free', 'open', $now, $now)"
sql "INSERT INTO smartCARS3_Flights (uuid, pilotID, kind, state, createdAt, updatedAt) VALUES ('CASECHECKA1', 1, 'free', 'open', $now, $now)" || fail "a case variant of a uuid collides with it"
[ "$(sql "SELECT GROUP_CONCAT(uuid) FROM smartCARS3_Flights WHERE uuid = 'casecheckA1'")" = NULL ] || fail "a case variant of a uuid resolves to a stored flight"
[ "$(sql "SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_Flights' AND INDEX_NAME = 'flightStateUpdated'")" = 2 ] || fail "smartCARS3_Flights has no (state, updatedAt) index"
