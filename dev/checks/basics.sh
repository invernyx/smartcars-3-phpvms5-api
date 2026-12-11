check "GET / answers the 2.0.0 phpvms5 handler"
request GET /
expect_status 200
expect_json .apiVersion 2.0.0
expect_json .handler phpvms5
expect_json '.capabilities | join(",")' arrival-search,destination-routes,divert,flight-analyses,flight-destinations,flight-phases,verified-analyses
expect_header X-SmartCARS-Capability flight-phases

check "GET /?v=1.0.2 falls back to 2.0.0"
request GET "/?v=1.0.2"
expect_status 200
expect_json .apiVersion 2.0.0

check "GET pireps/search answers the pilot's PIREPs"
session=$(login 1 password)
request GET pireps/search "" "$session"
expect_status 200
expect_json 'type' array
expect_json 'length' 1
