check "OPTIONS and HEAD on / answer the flight-phases capability with no body"
request OPTIONS /
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability flight-phases
request HEAD /
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability flight-phases

check "OPTIONS flights/destinations answers its two capabilities with no body"
request OPTIONS flights/destinations
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability "flight-destinations, destination-routes"

check "OPTIONS flights/search/arrivals answers the arrival-search capability"
request OPTIONS flights/search/arrivals
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability arrival-search

check "OPTIONS on the new routes answers their capabilities, gated by the settings"
request OPTIONS flights/divert
expect_status 200
expect_header X-SmartCARS-Capability divert
request OPTIONS pireps/analyses
expect_header X-SmartCARS-Capability "flight-analyses, verified-analyses"
request OPTIONS pireps/analyses/search
expect_header X-SmartCARS-Capability "flight-analyses, verified-analyses"
request OPTIONS flights/free/start
expect_header X-SmartCARS-Capability ""
set_module_config "'freeFlights' => true, 'diversions' => false"
request OPTIONS flights/free/start
expect_header X-SmartCARS-Capability free-flights
request OPTIONS flights/divert
expect_header X-SmartCARS-Capability ""
clear_module_config

check "OPTIONS on a route without a capability sends no capability header"
request OPTIONS flights/bookings
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability ""

check "A wrongly typed field answers 400 invalid_request"
session=$(login 1 password)
request POST flights/cancel '{"bidID":"x"}' "$session"
expect_status 400
expect_json .code invalid_request

check "A module request moves a version 3 install to the current version with the filed-flight table"
session=$(login 1 password)
sql 'DROP TABLE IF EXISTS smartCARS3_PirepData'
sql 'UPDATE smartCARS3_Schema SET version = 3'
request GET data/news "" "$session"
expect_status 200
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 5 ] || fail "smartCARS3_Schema does not hold 5"
[ "$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_PirepData'")" = 1 ] || fail "smartCARS3_PirepData does not exist"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_PirepData'")" = pirepID,pilotID,score,cruiseLevel,blockFuel,zfw,blockOffTime,blockOnTime,blockTime,passengers,cargo,network,simVersion,filedAt,trackingID,plannedArrival ] || fail "smartCARS3_PirepData does not have the expected columns"
