check "OPTIONS and HEAD on / answer the root capabilities with no body"
request OPTIONS /
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability "flight-phases, smartcars-tokens"
request HEAD /
expect_status 200
expect_empty_body
expect_header X-SmartCARS-Capability "flight-phases, smartcars-tokens"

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
[ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 11 ] || fail "smartCARS3_Schema does not hold 11"
[ "$(sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_PirepData'")" = 1 ] || fail "smartCARS3_PirepData does not exist"
[ "$(sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'smartCARS3_PirepData'")" = pirepID,pilotID,score,cruiseLevel,blockFuel,zfw,blockOffTime,blockOnTime,blockTime,passengers,cargo,network,simVersion,filedAt,trackingID,plannedArrival ] || fail "smartCARS3_PirepData does not have the expected columns"

column_shapes() {
    sql "SELECT GROUP_CONCAT(CONCAT_WS(':', COLUMN_NAME, DATA_TYPE, IFNULL(CHARACTER_MAXIMUM_LENGTH, '-'), IS_NULLABLE, IFNULL(COLUMN_DEFAULT, 'null'), IFNULL(COLLATION_NAME, '-'), IF(EXTRA = '', '-', EXTRA)) ORDER BY ORDINAL_POSITION SEPARATOR ' ') FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$1'"
}

index_columns() {
    sql "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$1' AND INDEX_NAME = '$2'"
}

table_options() {
    sql "SELECT CONCAT(ENGINE, ':', TABLE_COLLATION) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$1'"
}

expect_tables_at_current_schema() {
    [ "$(sql 'SELECT MAX(version) FROM smartCARS3_Schema')" = 11 ] || fail "smartCARS3_Schema does not hold 11"
    local table
    for table in smartCARS3_Tokens smartCARS3_SignedNonces smartCARS3_RegistrationEvents smartCARS3_Housekeeping smartCARS3_AutoUpdate; do
        case "$(table_options "$table")" in
            InnoDB:utf8_general_ci | InnoDB:utf8mb3_general_ci) ;;
            *) fail "$table options: $(table_options "$table")" ;;
        esac
    done
    [ "$(column_shapes smartCARS3_Tokens)" = "tokenHash:char:64:NO:null:ascii_bin:- pilotID:int:-:NO:null:-:- deviceReference:varchar:64:NO::ascii_bin:- isLink:tinyint:-:NO:0:-:- saltFingerprint:char:64:NO:null:ascii_bin:- createdAt:int:-:NO:null:-:- lastUsedAt:int:-:YES:null:-:-" ] || fail "smartCARS3_Tokens columns: $(column_shapes smartCARS3_Tokens)"
    [ "$(index_columns smartCARS3_Tokens PRIMARY)" = tokenHash ] || fail "smartCARS3_Tokens primary key: $(index_columns smartCARS3_Tokens PRIMARY)"
    [ "$(index_columns smartCARS3_Tokens tokensPilotDevice)" = pilotID,deviceReference ] || fail "smartCARS3_Tokens has no tokensPilotDevice index"
    [ "$(index_columns smartCARS3_Tokens tokensIdle)" = isLink,lastUsedAt ] || fail "smartCARS3_Tokens has no tokensIdle index"
    [ "$(column_shapes smartCARS3_SignedNonces)" = "nonce:char:32:NO:null:ascii_bin:- keepUntil:int:-:NO:null:-:-" ] || fail "smartCARS3_SignedNonces columns: $(column_shapes smartCARS3_SignedNonces)"
    [ "$(index_columns smartCARS3_SignedNonces PRIMARY)" = nonce ] || fail "smartCARS3_SignedNonces primary key: $(index_columns smartCARS3_SignedNonces PRIMARY)"
    [ "$(index_columns smartCARS3_SignedNonces signedNoncesKeepUntil)" = keepUntil ] || fail "smartCARS3_SignedNonces has no signedNoncesKeepUntil index"
    [ "$(column_shapes smartCARS3_RegistrationEvents)" = "id:int:-:NO:null:-:auto_increment kind:varchar:16:NO:null:ascii_bin:- createdAt:int:-:NO:null:-:-" ] || fail "smartCARS3_RegistrationEvents columns: $(column_shapes smartCARS3_RegistrationEvents)"
    [ "$(index_columns smartCARS3_RegistrationEvents PRIMARY)" = id ] || fail "smartCARS3_RegistrationEvents primary key: $(index_columns smartCARS3_RegistrationEvents PRIMARY)"
    [ "$(index_columns smartCARS3_RegistrationEvents registrationEventsKind)" = kind,createdAt ] || fail "smartCARS3_RegistrationEvents has no registrationEventsKind index"
    [ "$(column_shapes smartCARS3_Housekeeping)" = "name:varchar:32:NO:null:ascii_bin:- ranAt:int:-:NO:null:-:-" ] || fail "smartCARS3_Housekeeping columns: $(column_shapes smartCARS3_Housekeeping)"
    [ "$(index_columns smartCARS3_Housekeeping PRIMARY)" = name ] || fail "smartCARS3_Housekeeping primary key: $(index_columns smartCARS3_Housekeeping PRIMARY)"
    local auto_update_columns
    auto_update_columns=$(column_shapes smartCARS3_AutoUpdate | sed 's/utf8mb3_/utf8_/g')
    [ "$auto_update_columns" = "id:tinyint:-:NO:null:-:- lastNudgeAt:int:-:YES:null:-:- rolledBackVersion:varchar:16:YES:null:ascii_bin:- rolledBackReason:varchar:255:YES:null:utf8_general_ci:- lastResultAt:int:-:YES:null:-:- lastResultVersion:varchar:16:YES:null:ascii_bin:- lastResult:varchar:255:YES:null:utf8_general_ci:-" ] || fail "smartCARS3_AutoUpdate columns: $auto_update_columns"
    [ "$(index_columns smartCARS3_AutoUpdate PRIMARY)" = id ] || fail "smartCARS3_AutoUpdate primary key: $(index_columns smartCARS3_AutoUpdate PRIMARY)"
}

check "A first request puts the sample config in place whole and leaves no temporary copy"
clear_module_config
request GET /
expect_status 200
if ! cmp -s "$MODULE_CONFIG_FILE" /module-root/smartcars-config.sample.php; then
    fail "smartcars-config.php is not a whole copy of the sample"
fi
if [ -n "$(find /module-root -maxdepth 1 -name 'smartcars-config.php.*')" ]; then
    fail "a temporary copy was left: $(find /module-root -maxdepth 1 -name 'smartcars-config.php.*')"
fi

check "The sample config is linked into place only where no site config exists, and no temporary copy is left"
MODULE_URL="${SIGNER_URL%/*}" request GET config-place-check.php?v=2.2.0
expect_status 200
expect_json '.overExisting.isPlaced' false
expect_json '.overExisting.site' site
expect_json '.overNothing.isPlaced' true
expect_json '.overNothing.isSample' true
# Only a hard link leaves both names: the dev host takes the link() path, not the rename() fallback.
expect_json '.overNothing.isTemporaryKept' true
expect_json '.sampleOverExisting.site' site
expect_json '.sampleOverExisting.files' smartcars-config.php,smartcars-config.sample.php
expect_json '.sampleOverNothing.isSample' true
expect_json '.sampleOverNothing.files' smartcars-config.php,smartcars-config.sample.php

check "A first module request on a site with no module tables creates every table at the current schema"
drop_module_tables
request GET pilot/statistics
expect_status 401
expect_tables_at_current_schema

check "A module request moves a version 5 install to version 11 and keeps its data"
session=$(login 1 password)
sql 'DROP TABLE IF EXISTS smartCARS3_Tokens, smartCARS3_SignedNonces, smartCARS3_RegistrationEvents, smartCARS3_Housekeeping, smartCARS3_AutoUpdate'
sql 'UPDATE smartCARS3_Schema SET version = 5'
sql 'INSERT INTO smartCARS3_FiledFlights (pilotID, bidID, pirepID, filedAt) VALUES (1, 4242, 1, 1700000000)'
request GET pilot/statistics "" "$session"
expect_status 200
expect_json .pirepsFiled 1
expect_tables_at_current_schema
[ "$(sql 'SELECT CONCAT(pilotID, ":", pirepID, ":", filedAt) FROM smartCARS3_FiledFlights WHERE bidID = 4242')" = 1:1:1700000000 ] || fail "the filed flight row was not kept"
[ "$(sql 'SELECT COUNT(*) FROM smartCARS3_Sessions WHERE pilotID = 1')" -ge 1 ] || fail "the session rows were not kept"
