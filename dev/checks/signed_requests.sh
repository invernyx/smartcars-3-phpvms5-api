SIGNED_ROUTE=smartcars/token/revoke
BODY_MARKER=sct_BodyMarkerThatNoLogLineMayHold0123456789abc
REVOKE_BODY="{\"token\":\"$BODY_MARKER\"}"
REFUSED_LOG='smartCARS: signed request refused: '

send_signed() {
    request POST "$SIGNED_ROUTE" "${1:-$REVOKE_BODY}" "" "${SIGNED_HEADERS[@]}"
}

expect_signature_refused() {
    expect_status 401
    expect_json .message Unauthorized
    expect_json .code signature_refused
    expect_log "$REFUSED_LOG$1 for $SITE_SCRIPT_URL"
    expect_nothing_of_the_request_logged
}

expect_nothing_of_the_request_logged() {
    expect_no_log "$BODY_MARKER"
    if [ -n "$SIGNED_SIGNATURE" ]; then
        expect_no_log "$SIGNED_SIGNATURE"
    fi
    if [ -n "$SIGNED_NONCE" ]; then
        expect_no_log "$SIGNED_NONCE"
    fi
}

expect_invalid_request() {
    expect_status 400
    expect_json .message 'Invalid request'
    expect_json .code invalid_request
    expect_nothing_of_the_request_logged
}

nonce_count() {
    sql "SELECT COUNT(*) FROM smartCARS3_SignedNonces WHERE nonce = '$1'"
}

bytes_of() {
    head -c "$1" /dev/zero | tr '\0' 'a'
}

check "a signed request is accepted once and its nonce kept until its expiry plus 60 s"
sign_request revoke "$REVOKE_BODY"
send_signed
expect_status 204
expect_empty_body
expect_no_log "$REFUSED_LOG"
expect_nothing_of_the_request_logged
if [ "$(sql "SELECT keepUntil FROM smartCARS3_SignedNonces WHERE nonce = '$SIGNED_NONCE'")" != "$((SIGNED_EXPIRES + 60))" ]; then
    fail "the nonce is not stored with keepUntil = expires + 60"
fi

check "the same request again is refused: nonce"
send_signed
expect_signature_refused nonce

check "a signed request needs no session and ignores a bad one"
sign_request revoke "$REVOKE_BODY"
request POST "$SIGNED_ROUTE" "$REVOKE_BODY" "not-a-session" "${SIGNED_HEADERS[@]}"
expect_status 204

check "a signed route without any header is refused: headers, not for a missing session"
SIGNED_SIGNATURE=
SIGNED_NONCE=
request POST "$SIGNED_ROUTE" "$REVOKE_BODY"
expect_signature_refused headers

check "two identical requests sent at once: one accepted, one refused"
for round in 1 2 3 4 5; do
    sign_request revoke "$REVOKE_BODY"
    curl_headers=()
    for header in "${SIGNED_HEADERS[@]}"; do
        curl_headers+=(-H "$header")
    done
    for copy in 1 2; do
        curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' "${curl_headers[@]}" \
            --data "$REVOKE_BODY" "$MODULE_URL/$SIGNED_ROUTE" > "/tmp/race-$copy" &
    done
    wait
    statuses=$(sort /tmp/race-1 /tmp/race-2 | tr '\n' ' ')
    if [ "$statuses" != "204 401 " ]; then
        fail "round $round answered $statuses"
    fi
    if [ "$(nonce_count "$SIGNED_NONCE")" != 1 ]; then
        fail "round $round did not store its nonce once"
    fi
done

check "an expiry more than 60 s past is refused: expired"
sign_request revoke "$REVOKE_BODY" "expires=$(($(date +%s) - 120))"
send_signed
expect_signature_refused expired
if [ "$(nonce_count "$SIGNED_NONCE")" != 0 ]; then
    fail "a refused request stored its nonce"
fi

check "an expiry more than 360 s ahead is refused: expired"
sign_request revoke "$REVOKE_BODY" "expires=$(($(date +%s) + 480))"
send_signed
expect_signature_refused expired

check "an expiry 30 s past is still accepted"
sign_request revoke "$REVOKE_BODY" "expires=$(($(date +%s) - 30))"
send_signed
expect_status 204

check "a key id that is not in the key id form is refused: headers"
sign_request revoke "$REVOKE_BODY" "keyId=Airline-Dev-Test"
send_signed
expect_signature_refused headers

check "a key id the module does not hold is refused: key"
sign_request revoke "$REVOKE_BODY" "keyId=airline-dev-unknown"
send_signed
expect_signature_refused key

check "another key under the test key's id is refused: signature"
sign_request revoke "$REVOKE_BODY" "key=stranger"
send_signed
expect_signature_refused signature
if [ "$(nonce_count "$SIGNED_NONCE")" != 0 ]; then
    fail "a refused request stored its nonce"
fi

check "a signature over another body is refused: signature"
sign_request revoke "{\"token\":\"sct_another\"}"
send_signed
expect_signature_refused signature

check "a body with one more space than the signed one is refused: signature"
sign_request revoke "$REVOKE_BODY"
send_signed "$REVOKE_BODY "
expect_signature_refused signature

check "a signature that is not the base64 of 64 bytes is refused: headers"
sign_request revoke "$REVOKE_BODY"
valid_signature=$SIGNED_SIGNATURE
SIGNED_SIGNATURE='!!!'
signed_headers
send_signed
expect_signature_refused headers
SIGNED_SIGNATURE=$(printf '%s' "$valid_signature" | base64 -d | head -c 63 | base64 | tr -d '\n')
signed_headers
send_signed
expect_signature_refused headers
SIGNED_SIGNATURE=$(head -c 64 /dev/zero | base64 | tr -d '\n')
signed_headers
send_signed
expect_signature_refused headers

check "each missing header is refused: headers"
sign_request revoke "$REVOKE_BODY"
for missing in 0 1 2 3; do
    kept=()
    for index in 0 1 2 3; do
        if [ "$index" != "$missing" ]; then
            kept+=("${SIGNED_HEADERS[$index]}")
        fi
    done
    request POST "$SIGNED_ROUTE" "$REVOKE_BODY" "" "${kept[@]}"
    expect_signature_refused headers
done
send_signed
expect_status 204

check "a malformed nonce or expiry is refused: headers"
sign_request revoke "$REVOKE_BODY" "nonce=0123456789ABCDEF0123456789ABCDEF"
send_signed
expect_signature_refused headers
sign_request revoke "$REVOKE_BODY" "nonce=0123456789abcdef0123456789abcde"
send_signed
expect_signature_refused headers
sign_request revoke "$REVOKE_BODY" "nonce=0123456789abcdef0123456789abcdef0"
send_signed
expect_signature_refused headers
sign_request revoke "$REVOKE_BODY" "expires=$(date +%s)a"
send_signed
expect_signature_refused headers
sign_request revoke "$REVOKE_BODY" "expires=-$(date +%s)"
send_signed
expect_signature_refused headers

check "a request signed for another purpose is refused: signature"
sign_request register "$REVOKE_BODY"
send_signed
expect_signature_refused signature

check "a request signed for another script URL is refused: signature"
sign_request revoke "$REVOKE_BODY" "scriptUrl=other.example/smartcars/api/phpvms5/"
send_signed
expect_signature_refused signature

check "the script URL never comes from the request's Host header"
sign_request revoke "$REVOKE_BODY" "scriptUrl=other.example/smartcars/api/phpvms5/"
request POST "$SIGNED_ROUTE" "$REVOKE_BODY" "" "${SIGNED_HEADERS[@]}" 'Host: other.example'
expect_signature_refused signature

check "a body of 4096 bytes is read, one of 4097 bytes is refused before the signature"
fill=$(bytes_of $((4096 - 12)))
body="{\"token\":\"$fill\"}"
sign_request revoke "$body"
send_signed "$body"
expect_invalid_request
expect_no_log "$REFUSED_LOG"
if [ "$(nonce_count "$SIGNED_NONCE")" != 1 ]; then
    fail "the 4096-byte request was not verified"
fi
body="{\"token\":\"a$fill\"}"
sign_request revoke "$body"
send_signed "$body"
expect_invalid_request
expect_no_log "$REFUSED_LOG"
if [ "$(nonce_count "$SIGNED_NONCE")" != 0 ]; then
    fail "a refused request stored its nonce"
fi
request POST "$SIGNED_ROUTE" "$body"
expect_status 400
expect_json .code invalid_request

check "a signed body that is not a JSON object is refused: invalid_request"
for body in '[]' '"x"' '{}' '[{"token":"a"}]' '{"token":' 'null' '7'; do
    sign_request revoke "$body"
    send_signed "$body"
    expect_invalid_request
done

check "the signed body is the raw body, never form fields"
sign_request revoke "token=$BODY_MARKER"
# Without a Content-Type of its own curl sends a form, which PHP also parses into \$_POST.
STATUS=$(curl -s -o /tmp/check-body -w '%{http_code}' -X POST -H "${SIGNED_HEADERS[0]}" -H "${SIGNED_HEADERS[1]}" -H "${SIGNED_HEADERS[2]}" -H "${SIGNED_HEADERS[3]}" \
    --data "token=$BODY_MARKER" "$MODULE_URL/$SIGNED_ROUTE")
BODY=$(cat /tmp/check-body)
expect_status 400
expect_json .code invalid_request

check "the scriptUrl setting replaces the derived script URL"
set_module_config "'scriptUrl' => ' HTTPS://VA.Example:443/phpvms/smartcars/api/phpvms5 '"
sign_request revoke "$REVOKE_BODY" "scriptUrl=va.example/phpvms/smartcars/api/phpvms5/"
send_signed
expect_status 204
sign_request revoke "$REVOKE_BODY"
send_signed
expect_status 401
expect_json .code signature_refused
expect_log "${REFUSED_LOG}signature for va.example/phpvms/smartcars/api/phpvms5/"

check "an unusable scriptUrl refuses every signed request: script_url, even with a 5000-byte body"
set_module_config "'scriptUrl' => 'https://203.0.113.5/x/'"
sign_request revoke "$REVOKE_BODY" "scriptUrl=203.0.113.5/x/"
send_signed
expect_status 401
expect_json .code signature_refused
expect_log "${REFUSED_LOG}script_url"
expect_nothing_of_the_request_logged
body="{\"token\":\"$(bytes_of 5000)\"}"
sign_request revoke "$body" "scriptUrl=203.0.113.5/x/"
send_signed "$body"
expect_status 401
expect_json .code signature_refused
expect_log "${REFUSED_LOG}script_url"

check "with scriptUrl empty the script URL is derived from SITE_URL and the module's folder"
set_module_config "'scriptUrl' => ''"
sign_request revoke "$REVOKE_BODY" "scriptUrl=web/smartcars/api/phpvms5/"
send_signed
expect_status 204
clear_module_config

check "the nonces whose time passed more than 60 s ago are deleted when a request is accepted, the others kept"
now=$(date +%s)
sql "INSERT INTO smartCARS3_SignedNonces (nonce, keepUntil) VALUES ('00000000000000000000000000000001', $((now - 600))), ('00000000000000000000000000000002', $((now + 300))), ('00000000000000000000000000000003', $((now - 5)))"
sign_request revoke "$REVOKE_BODY" "key=stranger"
send_signed
expect_status 401
if [ "$(nonce_count 00000000000000000000000000000001)" != 1 ]; then
    fail "a refused request deleted nonces"
fi
sign_request revoke "$REVOKE_BODY"
send_signed
expect_status 204
if [ "$(nonce_count 00000000000000000000000000000001)" != 0 ]; then
    fail "the nonce whose time passed was kept"
fi
if [ "$(nonce_count 00000000000000000000000000000002)" != 1 ]; then
    fail "a nonce still in its window was deleted"
fi
if [ "$(nonce_count 00000000000000000000000000000003)" != 1 ]; then
    fail "a nonce whose time passed less than 60 s ago was deleted"
fi

check "a nonce stored after its expiry plus skew is refused as late, not as a replay"
accepted_at=$(($(date +%s) - 200))
MODULE_URL="${SIGNER_URL%/*}" request GET "nonce-check.php?v=2.2.0&nonce=000000000000000000000000000000a1&acceptedAt=$accepted_at"
expect_status 200
expect_json .result late
MODULE_URL="${SIGNER_URL%/*}" request GET "nonce-check.php?v=2.2.0&nonce=000000000000000000000000000000a2&acceptedAt=$(date +%s)"
expect_status 200
expect_json .result true

check "a signed route answers 405 to any method but POST, before the signature"
sign_request revoke "$REVOKE_BODY"
for method in GET PUT DELETE PATCH; do
    request "$method" "$SIGNED_ROUTE" "$REVOKE_BODY" "" "${SIGNED_HEADERS[@]}"
    expect_status 405
    expect_json .message 'Method not allowed'
    expect_header Allow 'POST, OPTIONS, HEAD'
    expect_json .code invalid_request
    expect_no_log "$REFUSED_LOG"
done
if [ "$(nonce_count "$SIGNED_NONCE")" != 0 ]; then
    fail "a refused method stored the nonce"
fi
send_signed
expect_status 204

check "the test key is trusted on the dev site only"
as_live_site
sign_request revoke "$REVOKE_BODY"
send_signed
as_dev_site
expect_signature_refused key
expect_no_log 'test key'
send_signed
expect_status 204
expect_log 'smartCARS: the airline test key smartcars-airline-test-key.pem is trusted on this dev site'

check "the derived script URL holds the module folder's path under the phpVMS root, links resolved"
MODULE_URL="${SIGNER_URL%/*}" request GET script-url-check.php?v=2.2.0
expect_status 200
expect_json '.failures | join("; ")' ''
expect_json .cases 7

check "a request whose nonce cannot be stored is refused: nonce"
sql "RENAME TABLE smartCARS3_SignedNonces TO smartCARS3_SignedNoncesAway"
sign_request revoke "$REVOKE_BODY"
send_signed
sql "RENAME TABLE smartCARS3_SignedNoncesAway TO smartCARS3_SignedNonces"
expect_signature_refused nonce
expect_log 'smartCARS: a signed request nonce could not be stored'

check "the module's verifier answers every Convex sample as the sample says"
request GET /
module_version=$(printf '%s' "$BODY" | jq -r .apiVersion)
MODULE_URL="${SIGNER_URL%/*}" request GET "airline-samples-check.php?v=$module_version"
expect_status 200
expect_json '.failures | join("; ")' ''
expect_json .canonicalUrls 80
expect_json .cases 31
expect_json .accepted 9

check "the revoke route lists no capability, the module lists smartcars-tokens while tokens are on"
request OPTIONS "$SIGNED_ROUTE"
expect_status 200
expect_header X-SmartCARS-Capability ''
request GET /
expect_json '.capabilities | join(",")' arrival-search,destination-routes,divert,flight-analyses,flight-destinations,flight-phases,flight-update-batch,smartcars-tokens,verified-analyses
