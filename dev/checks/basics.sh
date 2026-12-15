check "GET / answers the 2.2.0 phpvms5 handler"
request GET /
expect_status 200
expect_json .apiVersion 2.2.0
expect_json .handler phpvms5
expect_json '.capabilities | join(",")' arrival-search,destination-routes,divert,flight-analyses,flight-destinations,flight-phases,flight-update-batch,smartcars-tokens,verified-analyses
expect_header X-SmartCARS-Capability "flight-phases, smartcars-tokens"

check "GET /?v=1.0.2 falls back to 2.2.0"
request GET "/?v=1.0.2"
expect_status 200
expect_json .apiVersion 2.2.0

check "GET pireps/search answers the pilot's PIREPs"
session=$(login 1 password)
request GET pireps/search "" "$session"
expect_status 200
expect_json 'type' array
expect_json 'length' 1

check "GET pireps/search and pireps/details answer none of another pilot's PIREPs"
session7=$(login 7 password)
request GET pireps/search "" "$session7"
expect_status 200
expect_json 'length' 0
request GET 'pireps/details?id=1' "" "$session7"
expect_status 404
expect_json .message 'A PIREP with this ID was not found'
