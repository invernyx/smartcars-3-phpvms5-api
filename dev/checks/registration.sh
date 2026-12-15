SEED_PILOTS=7
NEW_PILOT=8
HOUR=3600
DAY=86400
REGISTRATION_SESSION_SECONDS=$((30 * DAY))
UNAVAILABLE_LOG='smartCARS registration unavailable: '
FAILED_LOG='smartCARS registration failed: '
SITE_URL="${MODULE_URL%/smartcars/*}"
CORE_REGISTER_URL="$SITE_URL/smartcars-dev/core-register.php"
LISTENER_DIR=/site-modules/SmartcarsCheckListener
EVENTS_FILE=/logs/registration-events.log
REFUSE_FLAG=/overrides/refuse-registration
THROW_FLAG=/overrides/fail-registration-complete
RACE_FLAG=/overrides/race-registration
ROOT_MYSQL=(mysql --skip-ssl -h db -u root -proot)
REGISTRATION_LOCK="smartcars_$(printf '%s' phpvms | md5sum | cut -c 1-8)_registration"
EVENTS_OFFSET=0

# A check stopped part way would leave the server strict, the trigger or the index behind for every later run.
clean_up_registration_server() {
    "${ROOT_MYSQL[@]}" -e "SET GLOBAL sql_mode = ''"
    sql "DROP TRIGGER IF EXISTS smartcars_check_refuse_pilot_insert"
    if [ "$(sql "SELECT COUNT(*) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'phpvms_pilots' AND INDEX_NAME = 'smartcarsCheckEmail'")" != 0 ]; then
        sql "ALTER TABLE phpvms_pilots DROP INDEX smartcarsCheckEmail"
    fi
}

REGISTRATION_PREVIOUS_EXIT_TRAP=$(trap -p EXIT)
run_registration_exit_traps() {
    clean_up_registration_server
    if [ -n "$REGISTRATION_PREVIOUS_EXIT_TRAP" ]; then
        eval "set -- ${REGISTRATION_PREVIOUS_EXIT_TRAP#trap -- }"
        eval "$1"
    fi
}
trap run_registration_exit_traps EXIT

remove_listener() {
    rm -rf "$LISTENER_DIR"
    rm -f "$REFUSE_FLAG" "$THROW_FLAG" "$RACE_FLAG"
}

# A phpVMS add-on module for this area only: it records the registration events it receives, refuses
# registration_precomplete while REFUSE_FLAG exists, registers the address itself first while RACE_FLAG does (a
# registration on the website winning the race), and throws from registration_complete while THROW_FLAG does.
install_listener() {
    remove_listener
    mkdir -p "$LISTENER_DIR"
    cat > "$LISTENER_DIR/SmartcarsCheckListener.php" <<'PHP'
<?php
class SmartcarsCheckListener extends CodonModule
{
    public function __construct()
    {
        parent::__construct();
        CodonEvent::addListener('SmartcarsCheckListener', array('registration_precomplete', 'registration_complete'));
    }

    public function EventListener($eventinfo)
    {
        $record = array('event' => $eventinfo[0], 'origin' => $eventinfo[1], 'post' => $eventinfo[2], 'pilotid' => RegistrationData::$pilotid);
        file_put_contents('/var/www/logs/registration-events.log', json_encode($record) . "\n", FILE_APPEND);
        if ($eventinfo[0] === 'registration_precomplete' && file_exists('/var/www/overrides/refuse-registration')) {
            $event = new CodonEvent();
            $event->Stop('registration_precomplete');
        }
        if ($eventinfo[0] === 'registration_precomplete' && file_exists('/var/www/overrides/race-registration')) {
            DB::query("INSERT INTO " . TABLE_PREFIX . "pilots (firstname, lastname, email, code, hub, password, salt, confirmed, joindate) VALUES ('Website', 'Pilot', '" . DB::escape($eventinfo[2]['email']) . "', 'VMS', 'KJFK', '', '', 0, NOW())");
        }
        if ($eventinfo[0] === 'registration_complete' && file_exists('/var/www/overrides/fail-registration-complete')) {
            throw new RuntimeException('the check listener failed');
        }
    }
}
PHP
}

events_since_mark() {
    if [ -f "$EVENTS_FILE" ]; then
        tail -c "+$((EVENTS_OFFSET + 1))" "$EVENTS_FILE"
    fi
}

register() {
    EVENTS_OFFSET=0
    if [ -f "$EVENTS_FILE" ]; then
        EVENTS_OFFSET=$(wc -c < "$EVENTS_FILE")
    fi
    sign_request register "$1"
    request POST smartcars/register "$1" "" "${SIGNED_HEADERS[@]}"
}

register_as() {
    register "$(jq -nc --arg email "$1" --arg name "$2" '{email: $email, name: $name}')"
}

open_registration() {
    set_module_config "'registration' => true${1:+, $1}"
}

expect_refusal() {
    expect_status "$1"
    expect_json .code "$2"
}

expect_unavailable() {
    expect_refusal 403 registration_unavailable
    expect_log "$UNAVAILABLE_LOG$1"
}

pilot_count() {
    sql "SELECT COUNT(*) FROM phpvms_pilots"
}

expect_pilot_count() {
    local count
    count=$(pilot_count)
    if [ "$count" != "$1" ]; then
        fail "expected $1 pilots, found $count"
    fi
}

expect_sql() {
    local actual
    actual=$(sql "$1")
    if [ "$actual" != "$2" ]; then
        fail "expected $2 from $1, got $actual"
    fi
}

event_count() {
    sql "SELECT COUNT(*) FROM smartCARS3_RegistrationEvents WHERE kind = '$1'"
}

# The module creates its tables at its first request after reset_fixtures dropped them.
create_module_tables() {
    request GET pilot/statistics
}

add_events() {
    local kind="$1" count="$2" age="$3" values="" i
    for i in $(seq 1 "$count"); do
        values="$values${values:+, }('$kind', UNIX_TIMESTAMP() - $age)"
    done
    sql "INSERT INTO smartCARS3_RegistrationEvents (kind, createdAt) VALUES $values"
}

expect_nothing_personal_logged() {
    local value
    for value in "$@"; do
        expect_no_log "$value"
    done
}

core_register() {
    curl -s -X POST -H 'Content-Type: application/json' --data "$1" "$CORE_REGISTER_URL" | jq -r '.pilotId'
}

core_read() {
    curl -s "$CORE_REGISTER_URL?read=$1"
}

hex_of() {
    printf '%s' "$1" | od -An -tx1 | tr -d ' \n'
}

install_listener

check "registration is closed by default: registration_closed, no pilot"
register_as new@example.com 'New Pilot'
expect_refusal 403 registration_closed
expect_json .message 'This VA does not take registrations from smartCARS'
expect_pilot_count "$SEED_PILOTS"

check "registration on with tokens off is closed"
open_registration "'tokens' => false"
register_as new@example.com 'New Pilot'
expect_refusal 403 registration_closed
expect_pilot_count "$SEED_PILOTS"

check "a registration setting that is not a boolean reads as off"
set_module_config "'registration' => 'yes'"
register_as new@example.com 'New Pilot'
expect_refusal 403 registration_closed
set_module_config "'registration' => 1"
register_as new@example.com 'New Pilot'
expect_refusal 403 registration_closed
expect_pilot_count "$SEED_PILOTS"

check "a closed registration answers before the body is read"
clear_module_config
register '{"unexpected":1}'
expect_refusal 403 registration_closed

check "the route is signed: an unsigned request or a signature for another purpose is refused"
open_registration
body=$(jq -nc '{email: "new@example.com", name: "New Pilot"}')
request POST smartcars/register "$body"
expect_refusal 401 signature_refused
sign_request token "$body"
request POST smartcars/register "$body" "" "${SIGNED_HEADERS[@]}"
expect_refusal 401 signature_refused
expect_pilot_count "$SEED_PILOTS"

check "a body outside the rules is refused: invalid_request"
long_email="$(head -c 244 /dev/zero | tr '\0' 'a')@example.com"
long_name=$(head -c 65 /dev/zero | tr '\0' 'n')
for body in \
    '{"email":"new@example.com"}' \
    '{"name":"New Pilot"}' \
    '{"email":"new@example.com","name":"New Pilot","code":"VMS"}' \
    '{"email":"new@example.com","name":12}' \
    '{"email":12,"name":"New Pilot"}' \
    '{"email":"new@example.com","name":null}' \
    '{"email":"new@example.com","name":["New Pilot"]}' \
    '{"email":"not-an-address","name":"New Pilot"}' \
    "$(jq -nc --arg email "$long_email" '{email: $email, name: "New Pilot"}')" \
    '{"email":"\"new pilot\"@example.com","name":"New Pilot"}' \
    '{"email":"new@[127.0.0.1]","name":"New Pilot"}' \
    '{"email":"new@example.com","name":""}' \
    '{"email":"new@example.com","name":"   "}' \
    '{"email":"new@example.com","name":"\u00a0\u3000"}' \
    "$(jq -nc --arg name "$long_name" '{email: "new@example.com", name: $name}')" \
    '{"email":"new@example.com","name":"New\u0007Pilot"}' \
    '{"email":"new@example.com","name":"New\nPilot"}' \
    '{"email":"new@example.com","name":"New\u2028Pilot"}' \
    '{"email":"new@example.com","name":"New\u202ePilot"}' \
    '{"email":"new@example.com","name":"New\u200bPilot"}' \
    '{"email":"new@example.com","name":"\ufeffNew Pilot"}' \
    '{"email":"new@example.com","name":"\u0301\u0301"}' \
    '{"email":"new@example.com","name":"\ue000"}' \
    '{"email":"new@example.com","name":"\u3164"}' \
    '{"email":"new@example.com","name":"\u2800"}'; do
    register "$body"
    expect_refusal 400 invalid_request
    expect_json .message 'Invalid request'
done
expect_pilot_count "$SEED_PILOTS"

check "edge spaces are trimmed, joiners and 64 characters are accepted, the address is lowercased"
register '{"email":"  Anna.Lee@Example.COM ","name":"\u00a0 anna lee\u3000"}'
expect_status 202
expect_sql "SELECT CONCAT(firstname, '|', lastname, '|', email) FROM phpvms_pilots WHERE pilotid = $NEW_PILOT" 'Anna|Lee|anna.lee@example.com'
register '{"email":"joiner@example.com","name":"A\u200dB C\u200cD"}'
expect_status 202
register "$(jq -nc --arg name "$(head -c 64 /dev/zero | tr '\0' 'n')" '{email: "long@example.com", name: $name}')"
expect_status 202

check "past 30 pilots from smartCARS in the last hour: too_many_registrations, before any address is looked up"
reset_fixtures
open_registration
create_module_tables
add_events created 30 10
register_as new@example.com 'New Pilot'
expect_refusal 429 too_many_registrations
expect_json .message 'Too many registrations from smartCARS, try again later'
register_as active@example.com 'Active Pilot'
expect_refusal 429 too_many_registrations
sql "INSERT INTO phpvms_airlines (code, name, enabled) VALUES ('SCA', 'Second Airline', 1)"
register_as new@example.com 'New Pilot'
expect_refusal 429 too_many_registrations
expect_pilot_count "$SEED_PILOTS"
expect_sql "SELECT COUNT(*) FROM smartCARS3_RegistrationEvents WHERE kind = 'email_registered'" 0

check "the 30th pilot of the hour is created, the next is refused, and older ones do not count"
reset_fixtures
open_registration
create_module_tables
add_events created 29 10
add_events created 5 $((HOUR + 60))
register_as thirtieth@example.com 'Thirtieth Pilot'
expect_status 202
register_as next@example.com 'Next Pilot'
expect_refusal 429 too_many_registrations
expect_pilot_count $((SEED_PILOTS + 1))

check "past 60 email_registered answers in the last hour: too_many_registrations"
reset_fixtures
open_registration
create_module_tables
add_events email_registered 59 10
register_as active@example.com 'Active Pilot'
expect_refusal 409 email_registered
register_as active@example.com 'Active Pilot'
expect_refusal 429 too_many_registrations
register_as new@example.com 'New Pilot'
expect_refusal 429 too_many_registrations
expect_pilot_count "$SEED_PILOTS"

check "two enabled airlines and no setting: registration_unavailable, reason airline"
reset_fixtures
open_registration
sql "INSERT INTO phpvms_airlines (code, name, enabled) VALUES ('SCA', 'Second Airline', 1), ('OFF', 'Disabled Airline', 0)"
register_as new@example.com 'New Pilot'
expect_unavailable airline
expect_json .message 'This VA cannot take registrations from smartCARS as it is set up'
expect_nothing_personal_logged new@example.com 'New Pilot'
open_registration "'registrationAirline' => 'OFF'"
register_as new@example.com 'New Pilot'
expect_unavailable airline
open_registration "'registrationAirline' => 'XYZ'"
register_as new@example.com 'New Pilot'
expect_unavailable airline
expect_pilot_count "$SEED_PILOTS"

check "the registrationAirline setting places the pilot in that airline"
open_registration "'registrationAirline' => 'SCA'"
register_as new@example.com 'New Pilot'
expect_status 202
expect_sql "SELECT code FROM phpvms_pilots WHERE email = 'new@example.com'" SCA

check "two hubs and no setting: registration_unavailable, reason home_airport"
reset_fixtures
open_registration
sql "UPDATE phpvms_airports SET hub = 1 WHERE icao = 'KBOS'"
register_as new@example.com 'New Pilot'
expect_unavailable home_airport
open_registration "'registrationHub' => 'KPHL'"
register_as new@example.com 'New Pilot'
expect_unavailable home_airport
open_registration "'registrationHub' => 'ZZZZ'"
register_as new@example.com 'New Pilot'
expect_unavailable home_airport
expect_pilot_count "$SEED_PILOTS"

check "the registrationHub setting places the pilot at that hub"
open_registration "'registrationHub' => 'KBOS'"
register_as new@example.com 'New Pilot'
expect_status 202
expect_sql "SELECT hub FROM phpvms_pilots WHERE email = 'new@example.com'" KBOS

check "a required custom field on the registration form: registration_unavailable, reason required_fields"
reset_fixtures
open_registration
sql "INSERT INTO phpvms_customfields (title, fieldname, value, type, public, showonregister, required) VALUES ('Callsign', 'CALLSIGN', '', 'text', 0, 1, 1)"
register_as new@example.com 'New Pilot'
expect_unavailable required_fields
expect_pilot_count "$SEED_PILOTS"
sql "UPDATE phpvms_customfields SET showonregister = 0 WHERE fieldname = 'CALLSIGN'"
register_as new@example.com 'New Pilot'
expect_status 202

check "another registration holding the lock past 10 s: registration_unavailable, reason busy"
reset_fixtures
open_registration
"${MYSQL[@]}" -N -B -e "SELECT GET_LOCK('$REGISTRATION_LOCK', 0); SELECT SLEEP(13);" > /dev/null &
holder=$!
sleep 1
register_as new@example.com 'New Pilot'
expect_unavailable busy
expect_json .message 'Another registration from smartCARS is in progress, try again in a moment'
wait "$holder"
expect_pilot_count "$SEED_PILOTS"

check "a registration that waited for the lock rechecks the limits"
reset_fixtures
open_registration
create_module_tables
add_events created 29 10
"${MYSQL[@]}" -N -B -e "SELECT GET_LOCK('$REGISTRATION_LOCK', 0); SELECT SLEEP(30);" > /dev/null 2>&1 &
registration_holder=$!
registration_holder_id=
if wait_for_sql "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE ID = IS_USED_LOCK('$REGISTRATION_LOCK') AND INFO LIKE 'SELECT SLEEP(%'" "the helper never held the registration lock"; then
    registration_holder_id=$(sql "SELECT IS_USED_LOCK('$REGISTRATION_LOCK')")
fi
waiting_body=$(jq -nc '{email: "active@example.com", name: "Active Pilot"}')
waiting_dir=$(mktemp -d)
sign_request register "$waiting_body"
curl -s -o "$waiting_dir/body" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
    "${SIGNED_HEADERS[@]/#/-H}" --data "$waiting_body" "$MODULE_URL/smartcars/register" > "$waiting_dir/status" &
waiting_registration=$!
wait_for_sql "SELECT COUNT(*) >= 1 FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT GET_LOCK%' AND STATE = 'User lock'" "the registration never waited on the registration lock"
add_events created 1 10
[ -n "$registration_holder_id" ] && sql "KILL $registration_holder_id"
wait "$waiting_registration"
wait "$registration_holder" 2> /dev/null
STATUS=$(cat "$waiting_dir/status")
BODY=$(cat "$waiting_dir/body")
rm -rf "$waiting_dir"
expect_refusal 429 too_many_registrations
expect_sql "SELECT COUNT(*) FROM smartCARS3_RegistrationEvents WHERE kind = 'email_registered'" 0

check "an address already used, in another case: email_registered, nothing written"
reset_fixtures
open_registration
register_as ACTIVE@Example.COM 'Active Pilot'
expect_refusal 409 email_registered
expect_json .message 'This email already has a pilot account at this VA'
expect_pilot_count "$SEED_PILOTS"
expect_sql "SELECT COUNT(*) FROM smartCARS3_Sessions" 0
expect_sql "SELECT CONCAT(COUNT(kind = 'created' OR NULL), ' ', COUNT(kind = 'email_registered' OR NULL)) FROM smartCARS3_RegistrationEvents" '0 1'
if [ -n "$(mail_since_mark)" ]; then
    fail "an email was sent for an address already used"
fi
if [ -n "$(events_since_mark)" ]; then
    fail "a registration event fired for an address already used"
fi

check "an add-on refusing registration_precomplete: registration_unavailable, reason addon, no pilot"
touch "$REFUSE_FLAG"
register_as new@example.com 'New Pilot'
expect_unavailable addon
expect_pilot_count "$SEED_PILOTS"
expect_sql "SELECT COUNT(*) FROM smartCARS3_RegistrationEvents WHERE kind = 'created'" 0
if ! events_since_mark | jq -e 'select(.event == "registration_precomplete" and .origin == "Registration" and .post.email == "new@example.com")' > /dev/null; then
    fail "registration_precomplete was not dispatched with the built values"
fi
if events_since_mark | grep -q registration_complete; then
    fail "registration_complete fired after the add-on refused"
fi
rm -f "$REFUSE_FLAG"

check "PILOT_AUTO_CONFIRM off: 202 pending, the pilot created as phpVMS's registration creates one"
reset_fixtures
open_registration
set_config EMAIL_NEW_REGISTRATION "'staff@example.com'"
register_as jane.doe@example.com 'jane van der Berg'
expect_status 202
expect_json .status pending
expect_json .pilotId "$NEW_PILOT"
expect_json '.token | length > 0' true
expect_sql "SELECT CONCAT_WS('|', firstname, lastname, email, code, location, hub, confirmed, retired, rankid, \`rank\`) FROM phpvms_pilots WHERE pilotid = $NEW_PILOT" 'Jane Van Der|Berg|jane.doe@example.com|VMS||KJFK|0|0|1|New Hire'
expect_sql "SELECT LENGTH(salt) = 32 AND password REGEXP '^[0-9a-f]{32}\$' AND ABS(TIMESTAMPDIFF(SECOND, joindate, NOW())) < 60 AND lastip = '' FROM phpvms_pilots WHERE pilotid = $NEW_PILOT" 1
expect_sql "SELECT g.name FROM phpvms_groupmembers m JOIN phpvms_groups g ON g.groupid = m.groupid WHERE m.pilotid = $NEW_PILOT" 'Active Pilots'
expect_sql "SELECT COUNT(*) FROM phpvms_activityfeed WHERE pilotid = $NEW_PILOT AND type = 2 AND refid = $NEW_PILOT" 1
expect_sql "SELECT COUNT(*) FROM smartCARS3_RegistrationEvents WHERE kind = 'created'" 1
mail=$(mail_since_mark)
for expected in 'To: staff@example.com' 'Subject: A user has registered' 'Subject: PHPVMS Registration'; do
    if ! printf '%s' "$mail" | grep -qF "$expected"; then
        fail "expected an email with: $expected"
    fi
done
if [ "$(printf '%s' "$mail" | grep -c '^To: jane.doe@example.com')" != 1 ] || printf '%s' "$mail" | grep -qF 'Subject: Registration at PHPVMS'; then
    fail "expected the confirmation email alone to the pilot"
fi
events=$(events_since_mark)
expected_post='{"code":"VMS","email":"jane.doe@example.com","firstname":"jane van der","hub":"KJFK","lastname":"Berg","location":""}'
for event in registration_precomplete registration_complete; do
    post=$(printf '%s' "$events" | jq -c --arg event "$event" 'select(.event == $event) | .post' | jq -cS .)
    if [ "$post" != "$expected_post" ]; then
        fail "$event received $post"
    fi
done
event_pilot=$(printf '%s' "$events" | jq -r 'select(.event == "registration_complete") | .pilotid')
if [ "$event_pilot" != "$NEW_PILOT" ]; then
    fail "registration_complete fired with RegistrationData::\$pilotid $event_pilot"
fi
if ! curl -s "$SITE_URL/lib/rss/latestpilots.rss" | grep -qF 'Jane Van Der Berg'; then
    fail "the latest pilots feed does not list the new pilot"
fi
expect_sql "SELECT expiry BETWEEN UNIX_TIMESTAMP() + $((REGISTRATION_SESSION_SECONDS - 60)) AND UNIX_TIMESTAMP() + $REGISTRATION_SESSION_SECONDS FROM smartCARS3_Sessions WHERE pilotID = $NEW_PILOT" 1
expect_nothing_personal_logged jane.doe@example.com 'Jane' 'Berg'

check "PILOT_AUTO_CONFIRM on: 201, the pilot accepted, no confirmation email"
reset_fixtures
open_registration
set_config PILOT_AUTO_CONFIRM true
set_config EMAIL_NEW_REGISTRATION "'staff@example.com'"
register_as auto@example.com 'Auto Pilot'
expect_status 201
expect_json .pilotId "$NEW_PILOT"
expect_json .status null
expect_json '.token | length > 0' true
expect_sql "SELECT CONCAT(confirmed, retired) FROM phpvms_pilots WHERE pilotid = $NEW_PILOT" 10
mail=$(mail_since_mark)
if printf '%s' "$mail" | grep -qF 'Subject: PHPVMS Registration'; then
    fail "a confirmation email was sent to an accepted pilot"
fi
for expected in 'Subject: A user has registered' 'Subject: Registration at PHPVMS'; do
    if ! printf '%s' "$mail" | grep -qF "$expected"; then
        fail "expected an email with: $expected"
    fi
done
clear_config

check "the token answered exchanges once the pilot is accepted, pilot_pending before"
reset_fixtures
open_registration
register_as pending@example.org 'Waiting Pilot'
expect_status 202
token=$(printf '%s' "$BODY" | jq -r .token)
pilot_id=$(printf '%s' "$BODY" | jq -r .pilotId)
exchange_body=$(jq -nc --arg apiKey "$token" '{apiKey: $apiKey}')
sign_request exchange "$exchange_body"
request POST smartcars/token/exchange "$exchange_body" "" "${SIGNED_HEADERS[@]}"
expect_refusal 409 pilot_pending
sql "UPDATE phpvms_pilots SET confirmed = 1 WHERE pilotid = $pilot_id"
sign_request exchange "$exchange_body"
request POST smartcars/token/exchange "$exchange_body" "" "${SIGNED_HEADERS[@]}"
expect_status 200
expect_json .pilotId "$pilot_id"

check "pilotId is pilot/login's dbID for that pilot"
sql "UPDATE phpvms_pilots SET password = MD5(CONCAT('password', salt)) WHERE pilotid = $pilot_id"
request POST 'pilot/login?username=pending@example.org' '{"password":"password"}'
expect_status 200
expect_json .dbID "$pilot_id"

check "an address with an apostrophe and accented names: phpVMS reads them as it reads a pilot it registered itself"
reset_fixtures
open_registration
register '{"email":"o'"'"'brien@example.com","name":"zo\u00eb \u00c9bert-M\u00fcller"}'
expect_status 202
module_pilot=$(printf '%s' "$BODY" | jq -r .pilotId)
core_pilot=$(core_register '{"firstname":"zo\u00eb","lastname":"\u00c9bert-M\u00fcller","email":"core-zoe@example.com","code":"VMS","hub":"KJFK"}')
module_read=$(core_read "$module_pilot")
core_read_back=$(core_read "$core_pilot")
for field in firstname lastname; do
    if [ "$(printf '%s' "$module_read" | jq -r ".$field")" != "$(printf '%s' "$core_read_back" | jq -r ".$field")" ]; then
        fail "$field reads $module_read for the module's pilot, $core_read_back for phpVMS's"
    fi
done
if [ "$(printf '%s' "$module_read" | jq -r .firstname)" != "$(hex_of "$(printf 'Zo\303\253')")" ]; then
    fail "the first name does not read back as Zoe with a diaeresis: $module_read"
fi
if [ "$(printf '%s' "$module_read" | jq -r .email)" != "$(hex_of "o'brien@example.com")" ]; then
    fail "the address does not read back: $module_read"
fi
expect_sql "SELECT COUNT(*) FROM phpvms_pilots WHERE email = 'o''brien@example.com'" 1

check "a CJK name registers and reads back as phpVMS's own registration stores it"
register '{"email":"yamada@example.com","name":"\u5c71\u7530 \u592a\u90ce"}'
expect_status 202
module_pilot=$(printf '%s' "$BODY" | jq -r .pilotId)
core_pilot=$(core_register '{"firstname":"\u5c71\u7530","lastname":"\u592a\u90ce","email":"core-yamada@example.com","code":"VMS","hub":"KJFK"}')
if [ "$(core_read "$module_pilot" | jq -c '{firstname, lastname}')" != "$(core_read "$core_pilot" | jq -c '{firstname, lastname}')" ]; then
    fail "the module's pilot reads $(core_read "$module_pilot"), phpVMS's $(core_read "$core_pilot")"
fi

check "with phpVMS's connection on another character set, the names are stored as phpVMS stores them"
set_config DB_CHARSET_NAME "'latin1'"
register '{"email":"latin@example.com","name":"zo\u00eb M\u00fcller"}'
expect_status 202
module_pilot=$(printf '%s' "$BODY" | jq -r .pilotId)
core_pilot=$(core_register '{"firstname":"zo\u00eb","lastname":"M\u00fcller","email":"core-latin@example.com","code":"VMS","hub":"KJFK"}')
expect_sql "SELECT COUNT(DISTINCT HEX(CONCAT(firstname, '|', lastname))) FROM phpvms_pilots WHERE pilotid IN ($module_pilot, $core_pilot)" 1
if [ "$(core_read "$module_pilot" | jq -r .firstname)" != "$(hex_of "$(printf 'Zo\303\253')")" ]; then
    fail "the first name does not read back through phpVMS: $(core_read "$module_pilot")"
fi
clear_config

check "a one-word name is the first name, with an empty last name"
register_as madonna@example.com 'madonna'
expect_status 202
expect_sql "SELECT CONCAT(firstname, '|', lastname) FROM phpvms_pilots WHERE email = 'madonna@example.com'" 'Madonna|'

check "an address longer than phpVMS keeps: registration_unavailable, reason email_length, nothing counted"
reset_fixtures
open_registration
long_label=$(head -c 50 /dev/zero | tr '\0' 'b')
register_as "a@$long_label.$(head -c 44 /dev/zero | tr '\0' 'c').com" 'Long Address'
expect_unavailable email_length
expect_pilot_count "$SEED_PILOTS"
expect_sql "SELECT COUNT(*) FROM smartCARS3_RegistrationEvents" 0
register_as "a@$long_label.$(head -c 43 /dev/zero | tr '\0' 'c').com" 'Long Address'
expect_status 202

check "a name with an apostrophe registers as written"
register_as conan@example.com "Conan O'Brien"
expect_status 202
expect_sql "SELECT CONCAT(firstname, '|', lastname) FROM phpvms_pilots WHERE email = 'conan@example.com'" "Conan|O'Brien"

check "a name part past 25 characters is cut as phpVMS's page stores it"
register_as long.part@example.com 'abcdefghijklmnopqrstuvwxyzabcd smith'
expect_status 202
expect_sql "SELECT CONCAT(firstname, '|', lastname) FROM phpvms_pilots WHERE email = 'long.part@example.com'" 'Abcdefghijklmnopqrstuvwxy|Smith'

check "on a strict server a long name part and a CJK name are stored as on a non-strict one"
reset_fixtures
open_registration
"${ROOT_MYSQL[@]}" -e "SET GLOBAL sql_mode = 'STRICT_TRANS_TABLES'"
register_as strict.long@example.com 'abcdefghijklmnopqrstuvwxyzabcd smith'
expect_status 202
register '{"email":"strict.cjk@example.com","name":"\u5c71\u7530 \u592a\u90ce"}'
expect_status 202
"${ROOT_MYSQL[@]}" -e "SET GLOBAL sql_mode = ''"
expect_sql "SELECT CONCAT(firstname, '|', lastname) FROM phpvms_pilots WHERE email = 'strict.long@example.com'" 'Abcdefghijklmnopqrstuvwxy|Smith'
expect_sql "SELECT CONCAT(firstname, '|', lastname) FROM phpvms_pilots WHERE email = 'strict.cjk@example.com'" '??|??'
expect_no_log "$FAILED_LOG"

check "an address registered on the website between the lookup and the insert: email_registered"
reset_fixtures
open_registration
create_module_tables
sql "ALTER TABLE phpvms_pilots ADD UNIQUE INDEX smartcarsCheckEmail (email)"
touch "$RACE_FLAG"
register_as raced@example.com 'Raced Pilot'
rm -f "$RACE_FLAG"
expect_refusal 409 email_registered
expect_sql "SELECT CONCAT(COUNT(*), ' ', MIN(firstname)) FROM phpvms_pilots WHERE email = 'raced@example.com'" '1 Website'
sql "ALTER TABLE phpvms_pilots DROP INDEX smartcarsCheckEmail"

check "an integrity error that is not about the address: registration_failed, no pilot"
sql "CREATE TRIGGER smartcars_check_refuse_pilot_insert BEFORE INSERT ON phpvms_pilots FOR EACH ROW SIGNAL SQLSTATE '23000' SET MESSAGE_TEXT = 'refused by the check'"
register_as refused@example.com 'Refused Pilot'
sql "DROP TRIGGER smartcars_check_refuse_pilot_insert"
expect_refusal 500 registration_failed
expect_log "${FAILED_LOG}PDOException SQLSTATE 23000"
expect_sql "SELECT COUNT(*) FROM phpvms_pilots WHERE email = 'refused@example.com'" 0

check "two registrations of one address at once: one created, one email_registered, one pilot"
reset_fixtures
open_registration
create_module_tables
body=$(jq -nc '{email: "twice@example.com", name: "Twice Pilot"}')
for run in 1 2; do
    sign_request register "$body"
    curl -s -o "/tmp/twice-$run-body" -w '%{http_code}' -H 'Content-Type: application/json' --data "$body" \
        "${SIGNED_HEADERS[@]/#/-H}" "$MODULE_URL/smartcars/register" > "/tmp/twice-$run-status" &
done
wait
statuses=$(printf '%s\n%s\n' "$(cat /tmp/twice-1-status)" "$(cat /tmp/twice-2-status)" | sort | tr '\n' ' ')
if [ "$statuses" != '202 409 ' ]; then
    fail "expected 202 and 409, got $statuses: $(cat /tmp/twice-1-body) $(cat /tmp/twice-2-body)"
fi
expect_sql "SELECT COUNT(*) FROM phpvms_pilots WHERE email = 'twice@example.com'" 1

check "a failure before phpVMS's registration steps keeps no pilot: registration_failed"
reset_fixtures
open_registration
create_module_tables
sql "RENAME TABLE smartCARS3_Sessions TO smartCARS3_SessionsAway"
register_as broken@example.com 'Broken Pilot'
expect_refusal 500 registration_failed
expect_json .message 'The registration failed'
expect_log "$FAILED_LOG"
expect_nothing_personal_logged broken@example.com 'Broken' 'Pilot'
sql "RENAME TABLE smartCARS3_SessionsAway TO smartCARS3_Sessions"
expect_pilot_count "$SEED_PILOTS"
if [ -n "$(mail_since_mark)" ]; then
    fail "an email was sent for a registration that failed"
fi

check "a failure once phpVMS's registration steps ran keeps the pilot and answers registration_failed"
touch "$THROW_FLAG"
register_as thrown@example.com 'Thrown Pilot'
expect_refusal 500 registration_failed
expect_log "${FAILED_LOG}RuntimeException"
expect_nothing_personal_logged thrown@example.com 'Thrown' 'the check listener failed'
expect_sql "SELECT COUNT(*) FROM phpvms_pilots WHERE email = 'thrown@example.com'" 1
rm -f "$THROW_FLAG"

check "OPTIONS smartcars/register and GET / list smartcars-register only while registration and tokens are on"
clear_module_config
request OPTIONS smartcars/register
expect_header X-SmartCARS-Capability ''
request GET /
expect_json '.capabilities | index("smartcars-register")' null
open_registration
request OPTIONS smartcars/register
expect_status 200
expect_header X-SmartCARS-Capability smartcars-register
request OPTIONS ''
if ! response_header X-SmartCARS-Capability | grep -qw smartcars-register; then
    fail "OPTIONS / does not list smartcars-register"
fi
request GET /
expect_json '.capabilities | index("smartcars-register") != null' true
open_registration "'tokens' => false"
request OPTIONS smartcars/register
expect_header X-SmartCARS-Capability ''
request GET /
expect_json '.capabilities | index("smartcars-register")' null

remove_listener
