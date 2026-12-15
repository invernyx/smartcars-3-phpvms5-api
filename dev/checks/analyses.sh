SAMPLES=/checks/analysis-samples

analysis_row() {
    sql "SELECT $2 FROM smartCARS3_FlightAnalyses WHERE pirepID = $1"
}

expect_row() {
    local actual
    actual=$(analysis_row "$1" "$2")
    if [ "$actual" != "$3" ]; then
        fail "PIREP $1 $2: expected $3, got ${actual:-<no row>}"
    fi
}

signed_upload() {
    local pirep="$1" landing="$2" takeoff="$3"
    jq -nc --argjson pirep "$pirep" --argjson landing "$landing" --argjson takeoff "$takeoff" \
        '{pirepID: $pirep, formatVersion: 2, landingAnalysis: {touchdown: {rateFpm: -500}, overall: "Firm", source: "unsigned"}, takeoffAnalysis: {source: "unsigned-takeoff"}, signedLandingAnalysis: $landing, signedTakeoffAnalysis: $takeoff}'
}

session=$(login 1 password)
session7=$(login 7 password)
for pirep in 101 102 103 104 105; do
    owner=1
    [ "$pirep" = 104 ] && owner=7
    sql "INSERT INTO phpvms_pireps (pirepid, pilotid, code, flightnum, depicao, arricao, route, route_details, aircraft, flighttime, flighttime_stamp, distance, landingrate, submitdate, modifieddate, accepted, log, \`load\`, fuelused, price, pilotpay, expenses, expenselist, revenue, source, exported, rawdata) VALUES ($pirep, $owner, 'VMS', '100', 'KJFK', 'KBOS', '', '', '1', '1.15', '01:15:00', 163, -120, NOW(), NOW(), 0, '', 120, 3500, 150, 18, 0, '', 0, 'smartCARS', 0, '')"
done
sql "INSERT INTO smartCARS3_PirepData (pirepID, pilotID, filedAt, trackingID) VALUES (101, 1, UNIX_TIMESTAMP(), 'AnTrack00001'), (103, 1, UNIX_TIMESTAMP(), 'antrack00001'), (104, 7, UNIX_TIMESTAMP(), 'AnTrack00001'), (105, 1, UNIX_TIMESTAMP(), NULL)"
landing=$(cat "$SAMPLES/landing.json")
takeoff=$(cat "$SAMPLES/takeoff.json")

check "POST pireps/analyses stores the parts and pireps/analyses/search answers them with {} kept and pirepID a string"
request POST pireps/analyses '{"pirepID":"101","formatVersion":3,"landingAnalysis":{"touchdown":{"rateFpm":-142.666},"overall":"Smooth","flags":{}},"flightScore":{"blended":87.456},"approachTrail":[],"takeoffAnalysis":{},"takeoffTrail":[{"a":1.0}],"debrief":{}}' "$session"
expect_status 200
expect_json '.status' 200
request POST pireps/analyses/search '{"pirepIDs":["101"]}' "$session"
expect_status 200
expect_json 'length' 1
expect_json '.[0].pirepID | type' string
expect_json '.[0].pirepID' 101
expect_json '.[0].formatVersion' 3
expect_json '.[0].debrief | type' object
expect_json '.[0].takeoffAnalysis | type' object
expect_json '.[0].landingAnalysis.flags | type' object
expect_json '.[0].approachTrail | type' array
expect_json '.[0].flightScore.blended' 87.456
case "$BODY" in *'"takeoffTrail":[{"a":1.0}]'*) ;; *) fail "1.0 lost its fraction: $BODY" ;; esac
expect_json '.[0].signedLandingAnalysis' null
expect_json '.[0].signedTakeoffAnalysis' null
expect_row 101 "pilotID, formatVersion, touchdownRateFpm, landingGrade, flightScore, landingVerified, takeoffVerified" "$(printf '1\t3\t-142.67\tSmooth\t87.46\t0\t0')"

check "POST pireps/analyses accepts an integer pirepID and search an integer id"
request POST pireps/analyses '{"pirepID":101,"formatVersion":0}' "$session"
expect_status 200
request POST pireps/analyses/search '{"pirepIDs":[101]}' "$session"
expect_status 200
expect_json '.[0].pirepID' 101
expect_json '.[0].formatVersion' 0

check "A second upload replaces the whole row"
request POST pireps/analyses '{"pirepID":"101","formatVersion":1,"landingAnalysis":{"overall":"Hard"}}' "$session"
request POST pireps/analyses '{"pirepID":"101","formatVersion":2,"debrief":{"x":1}}' "$session"
expect_status 200
expect_row 101 "COUNT(*), formatVersion, IFNULL(landingAnalysis, 'NULL'), IFNULL(landingGrade, 'NULL'), debrief" "$(printf '1\t2\tNULL\tNULL\t{"x":1}')"

check "Summary values out of range are stored as NULL"
request POST pireps/analyses '{"pirepID":"101","formatVersion":1,"landingAnalysis":{"touchdown":{"rateFpm":1000000},"overall":"abcdefghijklmnopqrstuvwxyz0123456"},"flightScore":{"blended":1000}}' "$session"
expect_status 200
expect_row 101 "IFNULL(touchdownRateFpm, 'NULL'), IFNULL(landingGrade, 'NULL'), IFNULL(flightScore, 'NULL')" "$(printf 'NULL\tNULL\tNULL')"
request POST pireps/analyses '{"pirepID":"101","formatVersion":1,"landingAnalysis":{"touchdown":{"rateFpm":"-100"},"overall":7},"flightScore":{"blended":"90"}}' "$session"
expect_row 101 "IFNULL(touchdownRateFpm, 'NULL'), IFNULL(landingGrade, 'NULL'), IFNULL(flightScore, 'NULL')" "$(printf 'NULL\tNULL\tNULL')"
request POST pireps/analyses '{"pirepID":"101","formatVersion":1,"landingAnalysis":{"touchdown":{"rateFpm":-999999.99},"overall":"abcdefghijklmnopqrstuvwxyz012345"},"flightScore":{"blended":-999.99}}' "$session"
expect_row 101 "touchdownRateFpm, landingGrade, flightScore" "$(printf -- '-999999.99\tabcdefghijklmnopqrstuvwxyz012345\t-999.99')"

check "An upload to another pilot's or an unknown PIREP answers 404"
request POST pireps/analyses '{"pirepID":"104","formatVersion":1}' "$session"
expect_status 404
expect_json '.message' 'PIREP not found'
request POST pireps/analyses '{"pirepID":"999","formatVersion":1}' "$session"
expect_status 404
request POST pireps/analyses '{"pirepID":"abc","formatVersion":1}' "$session"
expect_status 404
request POST pireps/analyses '{"pirepID":true,"formatVersion":1}' "$session"
expect_status 404
[ "$(sql 'SELECT COUNT(*) FROM smartCARS3_FlightAnalyses WHERE pirepID IN (104, 999)')" = 0 ] || fail "a row was stored for another pilot's or an unknown PIREP"

check "A body that is not a JSON object answers 422"
request POST pireps/analyses '[1,2]' "$session"
expect_status 422
expect_json '.message' 'A JSON object body is required'
request POST pireps/analyses '"text"' "$session"
expect_status 422
request POST pireps/analyses 'not json' "$session"
expect_status 422

check "A formatVersion that is not an integer >= 0 answers 422"
for version in -1 '"3"' 1.5 null 32768; do
    request POST pireps/analyses "{\"pirepID\":\"101\",\"formatVersion\":$version}" "$session"
    expect_status 422
done
request POST pireps/analyses '{"pirepID":"101","formatVersion":-1}' "$session"
expect_json '.message' 'formatVersion must be an integer >= 0'

check "pireps/analyses/search refuses a missing list or more than 100 ids"
request POST pireps/analyses/search '{}' "$session"
expect_status 422
expect_json '.message' 'pirepIDs is required'
ids=$(jq -nc '[range(1; 102) | tostring]')
request POST pireps/analyses/search "{\"pirepIDs\":$ids}" "$session"
expect_status 422
expect_json '.message' 'At most 100 pirepIDs are allowed'
ids=$(jq -nc '[range(1; 101) | tostring]')
request POST pireps/analyses/search "{\"pirepIDs\":$ids}" "$session"
expect_status 200

check "pireps/analyses/search answers the session pilot's rows only"
request POST pireps/analyses '{"pirepID":"104","formatVersion":1,"debrief":{"secret":1}}' "$session7"
expect_status 200
request POST pireps/analyses/search '{"pirepIDs":["104"]}' "$session"
expect_status 200
expect_json 'length' 0
request POST pireps/analyses/search '{"pirepIDs":["104"]}' "$session7"
expect_json 'length' 1

check "The analysis test key is trusted on the dev site only"
as_live_site
request POST pireps/analyses "$(signed_upload 101 "$landing" "$takeoff")" "$session"
as_dev_site
expect_status 200
expect_row 101 "landingVerified, takeoffVerified" "$(printf '0\t0')"

check "A signed analysis whose trackingId is the PIREP's stored tracking id is verified and replaces the unsigned copy"
request POST pireps/analyses "$(signed_upload 101 "$landing" "$takeoff")" "$session"
expect_status 200
expect_row 101 "landingVerified, takeoffVerified, touchdownRateFpm, landingGrade" "$(printf '1\t1\t-142.67\tButter')"
expect_row 101 "landingAnalysis LIKE '%\"source\":\"signed\"%', takeoffAnalysis, landingAnalysis LIKE '%Cura\\\\\\\\u00e7ao%'" "$(printf '1\t{"source":"signed-takeoff","rotation":{}}\t1')"
request POST pireps/analyses/search '{"pirepIDs":["101"]}' "$session"
expect_json '.[0].landingAnalysis.airport == "Cura\u00e7ao"' true
expect_json '.[0].landingAnalysis.flags | type' object
expect_json '.[0].takeoffAnalysis.rotation | type' object
expect_json '.[0].signedLandingAnalysis.payload' "$(printf '%s' "$landing" | jq -r .payload)"
expect_json '.[0].signedTakeoffAnalysis.signature' "$(printf '%s' "$takeoff" | jq -r .signature)"

check "A signed analysis on a PIREP with another, a NULL or no stored tracking id is stored unverified and answered 200"
for pirep in 103 105 102; do
    request POST pireps/analyses "$(signed_upload $pirep "$landing" "$takeoff")" "$session"
    expect_status 200
    expect_row $pirep "landingVerified, takeoffVerified, touchdownRateFpm, landingGrade, takeoffAnalysis" "$(printf '0\t0\t-500.00\tFirm\t{"source":"unsigned-takeoff"}')"
    expect_row $pirep "signedLandingAnalysis IS NOT NULL" 1
done

check "A bad signature, a wrong kind, another airline pilot, version 2 or no analysis is stored unverified"
bad=$(printf '%s' "$landing" | jq -c '.signature |= (if startswith("A") then "B" else "A" end) + .[1:]')
request POST pireps/analyses "$(signed_upload 101 "$bad" null)" "$session"
expect_status 200
expect_row 101 "landingVerified, landingGrade, signedLandingAnalysis IS NOT NULL, IFNULL(signedTakeoffAnalysis, 'NULL')" "$(printf '0\tFirm\t1\tNULL')"
request POST pireps/analyses "$(signed_upload 101 "$takeoff" "$landing")" "$session"
expect_status 200
expect_row 101 "landingVerified, takeoffVerified" "$(printf '0\t0')"
for sample in landing-other-pilot landing-version-2 landing-no-analysis; do
    request POST pireps/analyses "$(signed_upload 101 "$(cat "$SAMPLES/$sample.json")" null)" "$session"
    expect_status 200
    expect_row 101 "landingVerified, landingGrade" "$(printf '0\tFirm')"
done

check "A signed analysis of a pilot of another kind is not compared with the uploader"
request POST pireps/analyses "$(signed_upload 101 "$(cat "$SAMPLES/landing-tfdi-pilot.json")" null)" "$session"
expect_status 200
expect_row 101 "landingVerified, landingGrade" "$(printf '1\tButter')"

check "A malformed signed part is stored as NULL and unverified"
request POST pireps/analyses "$(signed_upload 101 '{"payload":"","signature":"x"}' '"text"')" "$session"
expect_status 200
expect_row 101 "landingVerified, takeoffVerified, IFNULL(signedLandingAnalysis, 'NULL'), IFNULL(signedTakeoffAnalysis, 'NULL')" "$(printf '0\t0\tNULL\tNULL')"
