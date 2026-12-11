check "GET / answers the 1.0.3 phpvms5 handler"
request GET /
expect_status 200
expect_json .apiVersion 1.0.3
expect_json .handler phpvms5

check "GET /?v=1.0.2 falls back to 1.0.3"
request GET "/?v=1.0.2"
expect_status 200
expect_json .apiVersion 1.0.3

check "GET pireps/search answers the pilot's PIREPs"
session=$(login 1 password)
request GET pireps/search "" "$session"
expect_status 200
expect_json 'type' array
expect_json 'length' 1
