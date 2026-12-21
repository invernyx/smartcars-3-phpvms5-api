MODULE_ROOT=/module-root
SITE_MODULES=/site-modules
PRISTINE=/tmp/auto-update-pristine
SOURCE_CHECK_URL="${MODULE_URL%/smartcars/*}/smartcars-dev/auto-update-source-check.php"
LOCKED_MODULE_URL="${MODULE_URL%/smartcars/*}/smartcars-dev/locked-module.php"
LOCKED_URL="${MODULE_URL/\/smartcars\//\/smartcars-locked\/}"
TOP_LEVEL_FILES=(api.php .htaccess LICENSE README.md smartcars-config.sample.php)
LOWER_VERSION=0.9.9
UPDATE_LOG=

request GET /
CURRENT=$(printf '%s' "$BODY" | jq -r .apiVersion)
NEXT="${CURRENT%.*}.$((${CURRENT##*.} + 1))"
AFTER_NEXT="${CURRENT%.*}.$((${CURRENT##*.} + 2))"

save_pristine() {
    rm -rf "$PRISTINE"
    mkdir -p "$PRISTINE"
    local file
    for file in "${TOP_LEVEL_FILES[@]}" "$CURRENT"; do
        cp -a "$MODULE_ROOT/$file" "$PRISTINE/"
    done
}

# The module folder as dev/sync-module.sh left it, whatever an update or a check did to it since.
restore_module() {
    find "$MODULE_ROOT" -mindepth 1 -maxdepth 1 -name '[0-9]*.[0-9]*.[0-9]*' -exec rm -rf {} +
    rm -rf "$MODULE_ROOT/notes.txt" "$MODULE_ROOT/custom" "$SITE_MODULES/evil-dotdot.php"
    local file
    for file in "${TOP_LEVEL_FILES[@]}"; do
        rm -f "$MODULE_ROOT/$file"
    done
    cp -a "$PRISTINE/." "$MODULE_ROOT/"
    chmod -R a+rwX "$MODULE_ROOT/$CURRENT"
    set_module_config "'autoUpdate' => true"
}

reset_auto_update() {
    sql 'DELETE FROM smartCARS3_AutoUpdate'
}

fake_release() {
    fake_github "$(jq -nc --arg tag "$1" --arg variant "${2:-good}" --arg release "${3:-plain}" '{latest: [{tag: $tag, variant: $variant, release: $release}]}')"
}

# Sends a nudge the module accepts, whatever ran before: the hour and the last result are cleared, the
# rolled-back version is kept. $1 is the tag the nudge names, empty for none.
start_update() {
    local body
    body=$(jq -nc --arg tag "${1:-}" '{reason: "release", tag: (if $tag == "" then null else $tag end)}')
    sql 'UPDATE smartCARS3_AutoUpdate SET lastNudgeAt = NULL, lastResultAt = NULL, lastResultVersion = NULL, lastResult = NULL'
    sign_nudge "$body"
    request POST auto-update "$body" "" "${NUDGE_HEADERS[@]}"
    expect_status 202
}

run_update() {
    start_update "${1:-}"
    wait_for_auto_update
    UPDATE_LOG=$(log_since_mark)
    if printf '%s' "$UPDATE_LOG" | grep -F 'smartCARS' | grep -qE '://|\?'; then
        fail "the update logged an address: $(printf '%s' "$UPDATE_LOG" | grep -F 'smartCARS' | grep -E '://|\?')"
    fi
}

update_result() {
    sql "SELECT CONCAT_WS('|', IFNULL(lastResultVersion, '-'), IFNULL(lastResult, '-')) FROM smartCARS3_AutoUpdate WHERE id = 1"
}

rolled_back() {
    sql "SELECT CONCAT_WS('|', IFNULL(rolledBackVersion, '-'), IFNULL(rolledBackReason, '-')) FROM smartCARS3_AutoUpdate WHERE id = 1"
}

expect_result() {
    local actual
    actual=$(update_result)
    [ "$actual" = "$1|$2" ] || fail "expected the result $1|$2, got $actual"
}

expect_result_like() {
    local actual
    actual=$(update_result)
    if [ "${actual%%|*}" != "$1" ] || ! printf '%s' "${actual#*|}" | grep -qE -- "$2"; then
        fail "expected the result $1|~$2, got $actual"
    fi
}

module_fingerprint() {
    (cd "$MODULE_ROOT" && { find . | sort | xargs stat -c '%a %n'; find . -type f | sort | xargs md5sum; } | md5sum)
}

module_listing() {
    (cd "$MODULE_ROOT" && find . -maxdepth 2 | sort | tr '\n' ' ')
}

served_version() {
    curl -s "$MODULE_URL/${1:-}" | jq -r .apiVersion
}

# GET / as the module's own health check asks it: always answered by the installed version.
health_check_answer() {
    curl -s -w '|%{http_code}' -H 'X-SmartCARS-Health-Check: 1' "$MODULE_URL/" | jq -Rr 'split("|") | ((.[0] | fromjson? | .apiVersion) // "-") + "|" + .[-1]'
}

expect_served() {
    local actual
    actual=$(served_version)
    [ "$actual" = "$1" ] || fail "expected the site to serve $1, got $actual"
}

expect_no_leftovers() {
    local leftovers
    leftovers=$(find "$MODULE_ROOT" -name '.update-*' | tr '\n' ' ')
    [ -z "$leftovers" ] || fail "staging left behind: $leftovers"
    leftovers=$(find "$MODULE_ROOT" -mindepth 1 -maxdepth 1 -name '[0-9]*.[0-9]*.[0-9]*' ! -name "$1" | tr '\n' ' ')
    [ -z "$leftovers" ] || fail "version folders other than $1 left behind: $leftovers"
}

# An update that must change nothing: the release named by the fake, then the result and the module folder.
expect_site_untouched() {
    local before="$1"
    [ "$(module_fingerprint)" = "$before" ] || fail "the module folder changed: $(module_listing)"
    [ ! -e "$SITE_MODULES/evil-dotdot.php" ] || fail "a file was written outside the module folder"
    expect_served "$CURRENT"
}

expect_refused() {
    local before
    restore_module
    reset_auto_update
    before=$(module_fingerprint)
    run_update "v$NEXT"
    expect_result_like "$1" "$2"
    expect_site_untouched "$before"
    [ "$(rolled_back)" = '-|-' ] || fail "a refused release was remembered as rolled back: $(rolled_back)"
}

expect_archive_refused() {
    fake_release "v$NEXT" "$1"
    expect_refused "$NEXT" "$2"
    [ "$(fake_github_hits asset)" = 1 ] || fail "the archive was asked for $(fake_github_hits asset) times"
}

expect_rolled_back() {
    local before="$1" reason="$2" state
    expect_result_like "$NEXT" "^rolled back: $reason"
    state=$(rolled_back)
    if [ "${state%%|*}" != "$NEXT" ] || ! printf '%s' "${state#*|}" | grep -qE -- "$reason"; then
        fail "expected $NEXT remembered as rolled back for ~$reason, got $state"
    fi
    expect_site_untouched "$before"
    expect_no_leftovers "$CURRENT"
}

leftover_staging() {
    local staging="$MODULE_ROOT/$1/.update-0123456789abcdef"
    mkdir -p "$staging/files" "$staging/backup"
    echo 'half an archive' > "$staging/release.zip"
    printf '%s' "$staging"
}

save_pristine
login 1 password >/dev/null

check "a good release is installed: the new version is served, the old folder and the staging are gone, nothing else is touched"
restore_module
reset_auto_update
fake_release "v$NEXT"
echo 'the admin wrote this' > "$MODULE_ROOT/notes.txt"
mkdir -p "$MODULE_ROOT/custom"
echo 'and this' > "$MODULE_ROOT/custom/keep.txt"
config_before=$(md5sum < "$MODULE_ROOT/smartcars-config.php")
folder_mode=$(stat -c %a "$MODULE_ROOT/$CURRENT/handlers")
file_mode=$(stat -c %a "$MODULE_ROOT/$CURRENT/handlers/phpvms5/environment.php")
api_mode=$(stat -c %a "$MODULE_ROOT/api.php")
run_update "v$NEXT"
expect_result "$NEXT" installed
expect_served "$NEXT"
[ "$(served_version "?v=$CURRENT")" = "$NEXT" ] || fail "?v=$CURRENT still answers $(served_version "?v=$CURRENT")"
modes=$(stat -c %a "$MODULE_ROOT/$NEXT" "$MODULE_ROOT/$NEXT/handlers/phpvms5/assets" "$MODULE_ROOT/$NEXT/handlers/phpvms5/assets/module.php" "$MODULE_ROOT/api.php" | tr '\n' ' ')
[ "$modes" = "$folder_mode $folder_mode $file_mode $api_mode " ] || fail "the new files have the modes $modes, the old ones had $folder_mode $folder_mode $file_mode $api_mode"
expect_no_leftovers "$NEXT"
[ "$(md5sum < "$MODULE_ROOT/smartcars-config.php")" = "$config_before" ] || fail "smartcars-config.php changed"
[ "$(cat "$MODULE_ROOT/notes.txt" 2>/dev/null)" = 'the admin wrote this' ] || fail "notes.txt was touched"
[ "$(cat "$MODULE_ROOT/custom/keep.txt" 2>/dev/null)" = 'and this' ] || fail "custom/keep.txt was touched"
for key in smartcars-nudge-test-key.pem smartcars-airline-test-key.pem smartcars-analysis-test-key.pem; do
    [ -e "$MODULE_ROOT/$key" ] || fail "$key is gone"
done
for file in "${TOP_LEVEL_FILES[@]}"; do
    [ -f "$MODULE_ROOT/$file" ] || fail "$file is gone"
done
grep -qF "\$defaultVersion = '$NEXT';" "$MODULE_ROOT/api.php" || fail "api.php does not serve $NEXT"
[ "$(rolled_back)" = '-|-' ] || fail "an installed release was remembered as rolled back: $(rolled_back)"
[ "$(fake_github_hits latest)" = 1 ] || fail "GitHub was asked $(fake_github_hits latest) times"
printf '%s' "$UPDATE_LOG" | grep -qF 'smartCARS: auto-update: installed' || fail "the result was not logged"
login 1 password >/dev/null || fail "the installed version does not sign a pilot in"

check "the installed version updates itself in turn"
fake_release "v$AFTER_NEXT"
run_update "v$AFTER_NEXT"
expect_result "$AFTER_NEXT" installed
expect_served "$AFTER_NEXT"
expect_no_leftovers "$AFTER_NEXT"

check "the nudge's 202 arrives well before a slow update ends, and the update still ends"
restore_module
reset_auto_update
fake_github '{"latest": [], "delaySec": 4}'
body='{"reason":"daily","tag":null}'
sign_nudge "$body"
answer=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' -X POST -H 'Content-Type: application/json' \
    -H "${NUDGE_HEADERS[0]}" -H "${NUDGE_HEADERS[1]}" --data "$body" "$MODULE_URL/auto-update")
[ "${answer%% *}" = 202 ] || fail "the nudge answered ${answer%% *}"
if [ "$(awk -v seconds="${answer##* }" 'BEGIN { print (seconds < 2) ? 1 : 0 }')" != 1 ]; then
    fail "the 202 took ${answer##* } s while the update waited 4 s for GitHub"
fi
[ "$(sql "SELECT IS_USED_LOCK($AUTO_UPDATE_LOCK_SQL) IS NOT NULL")" = 1 ] || fail "the update was not running after the 202"
[ "$(sql 'SELECT lastResult IS NULL FROM smartCARS3_AutoUpdate WHERE id = 1')" = 1 ] || fail "the update had ended at the 202: $(update_result)"
wait_for_auto_update
expect_result - 'skipped: no release published'

check "the result is recorded when the server closed the request's database connection during the update"
restore_module
reset_auto_update
fake_github '{"latest": [], "delaySec": 3}'
start_update
connection=$(sql "SELECT IS_USED_LOCK($AUTO_UPDATE_LOCK_SQL)")
if [ -z "$connection" ] || [ "$connection" = NULL ]; then
    fail "the update was not running after the 202"
else
    sql "KILL $connection"
fi
for _ in $(seq 1 100); do
    [ "$(sql 'SELECT lastResult IS NOT NULL FROM smartCARS3_AutoUpdate WHERE id = 1')" = 1 ] && break
    sleep 0.1
done
expect_result - 'skipped: no release published'
if log_since_mark | grep -qiE 'gone away|PHP (Warning|Fatal)'; then
    fail "the closed connection was logged: $(log_since_mark | grep -iE 'gone away|PHP (Warning|Fatal)')"
fi

check "a reconnect during the update takes the update lock again on the new connection"
restore_module
reset_auto_update
fake_github "$(jq -nc --arg tag "v$NEXT" '{latest: [{tag: $tag}], delaySec: 3}')"
start_update "v$NEXT"
connection=$(sql "SELECT IS_USED_LOCK($AUTO_UPDATE_LOCK_SQL)")
if [ -z "$connection" ] || [ "$connection" = NULL ]; then
    fail "the update was not running after the 202"
else
    sql "KILL $connection"
fi
wait_for_auto_update
expect_result "$NEXT" installed
expect_log 'the database connection was lost, the update lock was taken again on a new one'
expect_no_log 'the update lock was lost'
if log_since_mark | grep -qiE 'gone away|PHP (Warning|Fatal)'; then
    fail "the closed connection was logged: $(log_since_mark | grep -iE 'gone away|PHP (Warning|Fatal)')"
fi
expect_served "$NEXT"

check "a reconnect during the update that finds the update lock taken stops before any file changes"
restore_module
reset_auto_update
before=$(module_fingerprint)
fake_github "$(jq -nc --arg tag "v$NEXT" '{latest: [{tag: $tag}], delaySec: 3}')"
start_update "v$NEXT"
connection=$(sql "SELECT IS_USED_LOCK($AUTO_UPDATE_LOCK_SQL)")
if [ -z "$connection" ] || [ "$connection" = NULL ]; then
    fail "the update was not running after the 202"
else
    sql "KILL $connection"
fi
"${MYSQL[@]}" -N -B -e "SELECT GET_LOCK($AUTO_UPDATE_LOCK_SQL, 5); SELECT SLEEP(8);" > /dev/null &
holder_pid=$!
for _ in $(seq 1 100); do
    [ "$(sql 'SELECT lastResult IS NOT NULL FROM smartCARS3_AutoUpdate WHERE id = 1')" = 1 ] && break
    sleep 0.1
done
expect_result "$NEXT" 'failed: the update lock was lost'
expect_site_untouched "$before"
[ "$(rolled_back)" = '-|-' ] || fail "the release was remembered as rolled back: $(rolled_back)"
wait "$holder_pid"

check "the installed version is skipped"
fake_release "v$CURRENT"
expect_refused "$CURRENT" '^skipped: already installed$'
[ "$(fake_github_hits asset)" = 0 ] || fail "the archive was downloaded"

check "a lower version is skipped"
fake_release "v$LOWER_VERSION"
expect_refused "$LOWER_VERSION" "^skipped: release $LOWER_VERSION is older than the installed $CURRENT\$"
[ "$(fake_github_hits asset)" = 0 ] || fail "the archive was downloaded"

check "no published release is skipped"
fake_github
expect_refused - '^skipped: no release published$'

check "a draft, a prerelease, a tag that is no version and a release without its archive are refused"
fake_release "v$NEXT" good draft
expect_refused - '^failed: the latest release is a draft or a prerelease$'
fake_release "v$NEXT" good prerelease
expect_refused - '^failed: the latest release is a draft or a prerelease$'
fake_release "nightly"
expect_refused - '^failed: the latest release is not named after a version$'
fake_release "v$NEXT-beta"
expect_refused - '^failed: the latest release is not named after a version$'
fake_release "v0$NEXT"
expect_refused - '^failed: the latest release is not named after a version$'
fake_release "v${NEXT%.*}.0${NEXT##*.}"
expect_refused - '^failed: the latest release is not named after a version$'
fake_release "v$NEXT" good no-asset
expect_refused "$NEXT" "^failed: release $NEXT has no smartcars-phpvms5-api-$NEXT.zip\$"
[ "$(fake_github_hits asset)" = 0 ] || fail "another asset was downloaded"

check "GitHub still answering the installed release for a nudge that names another: one more try after 5 s, then a skip"
fake_release "v$CURRENT"
restore_module
reset_auto_update
started=$(date +%s)
run_update "v$NEXT"
waited=$(($(date +%s) - started))
expect_result "$CURRENT" 'skipped: already installed'
[ "$(fake_github_hits latest)" = 2 ] || fail "GitHub was asked $(fake_github_hits latest) times"
[ "$waited" -ge 5 ] || fail "the second try came after $waited s"
expect_served "$CURRENT"

check "a nudge that names the installed release, or none, asks GitHub once"
fake_release "v$CURRENT"
run_update "v$CURRENT"
[ "$(fake_github_hits latest)" = 1 ] || fail "GitHub was asked $(fake_github_hits latest) times for the installed tag"
fake_release "v$CURRENT"
run_update
[ "$(fake_github_hits latest)" = 1 ] || fail "GitHub was asked $(fake_github_hits latest) times without a tag"

check "GitHub answering the new release at the second try: installed"
restore_module
reset_auto_update
fake_github "$(jq -nc --arg old "v$CURRENT" --arg new "v$NEXT" '{latest: [{tag: $old}, {tag: $new}]}')"
run_update "v$NEXT"
expect_result "$NEXT" installed
expect_served "$NEXT"
[ "$(fake_github_hits latest)" = 2 ] || fail "GitHub was asked $(fake_github_hits latest) times"

check "an archive entry with ../ is refused, nothing written"
expect_archive_refused dotdot '^failed: the archive holds an entry with an unsafe name$'

check "an archive entry with an absolute path is refused"
expect_archive_refused absolute '^failed: the archive holds an entry with an unsafe name$'

check "an archive entry with backslashes is refused"
expect_archive_refused backslash '^failed: the archive holds an entry with an unsafe name$'

check "an archive with a link is refused"
expect_archive_refused symlink '^failed: the archive holds a link or a special file$'

check "an archive with a second version folder is refused"
expect_archive_refused second-version "^failed: the archive holds a folder other than $NEXT\$"

check "an archive whose version folder does not match the tag is refused"
expect_archive_refused wrong-version "^failed: the archive holds a folder other than $NEXT\$"

check "an archive with a .pem is refused, in the version folder or beside api.php"
expect_archive_refused pem '^failed: the archive holds a \.pem file$'
expect_archive_refused top-pem '^failed: the archive holds a \.pem file$'

check "an archive with a smartcars-config.php is refused"
expect_archive_refused config '^failed: the archive holds a smartcars-config\.php$'
expect_archive_refused nested-config '^failed: the archive holds a smartcars-config\.php$'

check "an archive with another top-level file, or without one of its own, is refused"
expect_archive_refused extra-top '^failed: the archive holds a file that is not part of a release$'
expect_archive_refused missing-top '^failed: the archive lacks \.htaccess$'
expect_archive_refused no-environment "^failed: the archive lacks $NEXT/handlers/phpvms5/environment\.php\$"

check "an archive whose api.php serves another version, or names none, is refused"
expect_archive_refused wrong-default-version "^failed: the archive's api\.php does not serve $NEXT\$"
expect_archive_refused no-default-version "^failed: the archive's api\.php does not serve $NEXT\$"

check "an archive with a PHP file that does not parse is refused"
expect_archive_refused syntax "^failed: syntax error in $NEXT/handlers/phpvms5/assets/broken\.php line [0-9]+\$"

check "a download that is no archive, or that GitHub refuses, fails"
expect_archive_refused not-zip '^failed: the archive could not be opened$'
expect_archive_refused status-500 '^failed: the download answered 500$'

check "an archive over 10 MiB is refused"
expect_archive_refused big '^failed: the answer is larger than 10485760 bytes$'
expect_archive_refused big-length '^failed: the answer is larger than 10485760 bytes$'

check "a download redirected to a host that is neither GitHub nor the fake is refused, and so is the sixth redirect"
expect_archive_refused redirect-foreign '^failed: redirected to an address that is not allowed$'
fake_release "v$NEXT" hops-6
expect_refused "$NEXT" '^failed: too many redirects$'
fake_release "v$NEXT" good foreign-asset
expect_refused "$NEXT" '^failed: the address is not allowed$'
[ "$(fake_github_hits asset)" = 0 ] || fail "the archive was asked for at an address that is not allowed"

check "a download redirected within the source is followed, up to 5 times"
restore_module
reset_auto_update
fake_release "v$NEXT" hops-5
run_update "v$NEXT"
expect_result "$NEXT" installed
expect_served "$NEXT"

check "outside the dev site the source is api.github.com, and only https GitHub hosts are downloaded from"
restore_module
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=0")
[ "$(printf '%s' "$answer" | jq -r .releaseUrl)" = 'https://api.github.com/repos/invernyx/smartcars-3-phpvms5-api/releases/latest' ] || fail "the release source is $(printf '%s' "$answer" | jq -r .releaseUrl)"
allowed=$(printf '%s' "$answer" | jq -r '.allowed | to_entries | map(select(.value)) | map(.key) | join(" ")')
expected_allowed='https://api.github.com/repos/invernyx/smartcars-3-phpvms5-api/releases/latest https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v1.0.0/a.zip https://release-assets.githubusercontent.com/a?sig=b%3D&c=d https://GitHub.com/a'
[ "$allowed" = "$expected_allowed" ] || fail "allowed addresses: $allowed"
refused=$(printf '%s' "$answer" | jq -r '.fetches | to_entries | map(select(.value != "refused: the address is not allowed")) | map(.key + ": " + .value) | join(", ")')
[ -z "$refused" ] || fail "fetched from the fake outside the dev site: $refused"
[ "$(printf '%s' "$answer" | jq -r '.fetches | length')" = 16 ] || fail "the source check answered: $answer"
[ "$(printf '%s' "$answer" | jq -r '.allowed | length')" = 23 ] || fail "the source check asked about $(printf '%s' "$answer" | jq -r '.allowed | length') addresses"
[ "$(printf '%s' "$answer" | jq -c '.clients')" = '{"curl and allow_url_fopen":"curl","curl only":"curl","allow_url_fopen only":"streams","neither":null,"this PHP":"curl"}' ] || fail "the HTTP client picked: $(printf '%s' "$answer" | jq -c '.clients')"

check "on the dev site the fake is the source, with the same limits through curl and through PHP streams"
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=1")
[ "$(printf '%s' "$answer" | jq -r .releaseUrl)" = "$FAKE_GITHUB_URL/repos/invernyx/smartcars-3-phpvms5-api/releases/latest" ] || fail "the release source is $(printf '%s' "$answer" | jq -r .releaseUrl)"
[ "$(printf '%s' "$answer" | jq -r '.allowed | to_entries | map(select(.value)) | length')" = 5 ] || fail "allowed addresses: $(printf '%s' "$answer" | jq -c .allowed)"
[ "$(printf '%s' "$answer" | jq -r ".allowed[\"http://localhost/smartcars-dev/fake-github.php/asset/good/$NEXT/a.zip\"]")" = false ] || fail "another host than the fake's is allowed"
size=$(wc -c < "/releases/smartcars-phpvms5-api-$NEXT.zip" | tr -d ' ')
for client in curl streams; do
    for variant in good redirect redirect-relative hops-5; do
        [ "$(printf '%s' "$answer" | jq -r ".fetches[\"$client $variant\"]")" = "answered 200 with $size bytes" ] || fail "$client $variant: $(printf '%s' "$answer" | jq -r ".fetches[\"$client $variant\"]")"
    done
    [ "$(printf '%s' "$answer" | jq -r ".fetches[\"$client hops-6\"]")" = 'refused: too many redirects' ] || fail "$client hops-6: $(printf '%s' "$answer" | jq -r ".fetches[\"$client hops-6\"]")"
    [ "$(printf '%s' "$answer" | jq -r ".fetches[\"$client redirect-foreign\"]")" = 'refused: redirected to an address that is not allowed' ] || fail "$client redirect-foreign: $(printf '%s' "$answer" | jq -r ".fetches[\"$client redirect-foreign\"]")"
    for variant in big big-length; do
        [ "$(printf '%s' "$answer" | jq -r ".fetches[\"$client $variant\"]")" = 'refused: the answer is larger than 10485760 bytes' ] || fail "$client $variant: $(printf '%s' "$answer" | jq -r ".fetches[\"$client $variant\"]")"
    done
done

check "outside the dev site the archive must be one of the module's own release assets"
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=0")
asset_allowed=$(printf '%s' "$answer" | jq -r '.assetAllowed | to_entries | map(select(.value)) | map(.key) | join(" ")')
[ "$asset_allowed" = "https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v$NEXT/smartcars-phpvms5-api-$NEXT.zip" ] || fail "allowed archive addresses: $asset_allowed"
[ "$(printf '%s' "$answer" | jq -r '.assetAllowed | length')" = 9 ] || fail "the source check asked about $(printf '%s' "$answer" | jq -r '.assetAllowed | length') archive addresses"
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=1")
[ "$(printf '%s' "$answer" | jq -r ".assetAllowed[\"$FAKE_GITHUB_URL/asset/good/$NEXT/a.zip\"]")" = true ] || fail "the fake's archive is not allowed on the dev site"

check "a release whose archive is elsewhere on github.com is refused, nothing written"
fake_release "v$NEXT" good other-repository-asset
expect_refused "$NEXT" '^failed: the address is not allowed$'
[ "$(fake_github_hits asset)" = 0 ] || fail "the fake's archive was asked for"

check "a release that answers another apiVersion is rolled back and remembered"
restore_module
reset_auto_update
fake_release "v$NEXT" health
before=$(module_fingerprint)
run_update "v$NEXT"
expect_rolled_back "$before" "the health check answered version 0\.0\.1 instead of $NEXT\$"

check "the next nudge skips the rolled-back release, without downloading it"
fake_release "v$NEXT" health
run_update "v$NEXT"
expect_result_like "$NEXT" "^skipped: this release was rolled back before \(the health check answered version 0\.0\.1 instead of $NEXT\)\$"
[ "$(fake_github_hits asset)" = 0 ] || fail "the archive was downloaded"
expect_site_untouched "$before"

check "clearing the rolled-back version retries the release"
fake_release "v$NEXT"
sql 'UPDATE smartCARS3_AutoUpdate SET rolledBackVersion = NULL, rolledBackReason = NULL'
run_update "v$NEXT"
expect_result "$NEXT" installed
expect_served "$NEXT"
expect_no_leftovers "$NEXT"

check "a release that breaks the site is rolled back: the site answers again"
restore_module
reset_auto_update
fake_release "v$NEXT" fatal
before=$(module_fingerprint)
run_update "v$NEXT"
expect_rolled_back "$before" 'the health check (answered 500|was not answered by the phpvms5 handler)'

check "a rollback removes a top-level file the site did not have"
restore_module
reset_auto_update
rm "$MODULE_ROOT/LICENSE"
fake_release "v$NEXT" health
before=$(module_fingerprint)
run_update "v$NEXT"
expect_rolled_back "$before" "the health check answered version 0\.0\.1 instead of $NEXT\$"
[ ! -e "$MODULE_ROOT/LICENSE" ] || fail "the release's LICENSE was left"

check "a release published after a rolled-back one is installed and clears it"
fake_release "v$AFTER_NEXT"
run_update "v$AFTER_NEXT"
expect_result "$AFTER_NEXT" installed
expect_served "$AFTER_NEXT"
[ "$(rolled_back)" = '-|-' ] || fail "the rolled-back version is still remembered: $(rolled_back)"

check "a site that cannot reach itself rolls back with the reason, and installs once it can"
restore_module
reset_auto_update
set_module_config "'autoUpdate' => true, 'scriptUrl' => 'http://unreachable.invalid/smartcars/api/phpvms5/'"
fake_release "v$NEXT"
before=$(module_fingerprint)
run_update "v$NEXT"
expect_rolled_back "$before" 'the health check failed: the request failed'
set_module_config "'autoUpdate' => true"
run_update "v$NEXT"
expect_result_like "$NEXT" '^skipped: this release was rolled back before \(the health check failed: the request failed'
sql 'UPDATE smartCARS3_AutoUpdate SET rolledBackVersion = NULL, rolledBackReason = NULL'
run_update "v$NEXT"
expect_result "$NEXT" installed
expect_served "$NEXT"

check "a health check redirected to another host fails, one redirected on the same host passes"
restore_module
reset_auto_update
set_module_config "'autoUpdate' => true, 'scriptUrl' => '$FAKE_GITHUB_URL/health/foreign/'"
fake_release "v$NEXT"
before=$(module_fingerprint)
run_update "v$NEXT"
expect_rolled_back "$before" 'the health check failed: redirected to an address that is not allowed'
[ "$(fake_github_hits health)" = 1 ] || fail "the health check was tried $(fake_github_hits health) times"
restore_module
reset_auto_update
fake_release "v$NEXT"
set_module_config "'autoUpdate' => true, 'scriptUrl' => '$FAKE_GITHUB_URL/health/same/'"
run_update "v$NEXT"
expect_result "$NEXT" installed
[ "$(fake_github_hits health)" = 1 ] || fail "the health check went $(fake_github_hits health) times through the redirect"

check "a health redirect from https to http is refused, at any hop, and so is one to another port; http to https on its default port is followed"
restore_module
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=1")
https_origin=https://web/smartcars/api/phpvms5/
http_origin=http://web/smartcars/api/phpvms5/
health_allowed=$(printf '%s' "$answer" | jq -r '.healthAllowed | to_entries | map(select(.value)) | map(.key) | join(",")')
expected_health_allowed="$https_origin https://web/elsewhere/,$https_origin https://web:443/elsewhere/,$http_origin https://web/elsewhere/,$http_origin https://web:443/elsewhere/,$http_origin http://web/elsewhere/"
[ "$health_allowed" = "$expected_health_allowed" ] || fail "health redirects allowed: $health_allowed"
[ "$(printf '%s' "$answer" | jq -r '.healthAllowed | length')" = 12 ] || fail "the source check answered: $answer"
health_hops_allowed=$(printf '%s' "$answer" | jq -r '.healthHopAllowed | to_entries | map(select(.value)) | map(.key) | join(",")')
expected_health_hops_allowed="$http_origin http://web/x/ http://web/elsewhere/,$http_origin https://web/x/ https://web/elsewhere/,$https_origin https://web/x/ https://web:443/elsewhere/"
[ "$health_hops_allowed" = "$expected_health_hops_allowed" ] || fail "health redirect hops allowed (origin, previous hop, target): $health_hops_allowed"
[ "$(printf '%s' "$answer" | jq -r '.healthHopAllowed | length')" = 4 ] || fail "the source check answered: $answer"
health_sequences=$(printf '%s' "$answer" | jq -r '.healthSequenceAllowed | to_entries | map(.key + " = " + .value) | join(";")')
expected_health_sequences="$http_origin https://web/x/ http://web/elsewhere/ = allowed,allowed,refused;$http_origin https://web:443/x/ = allowed,allowed;$http_origin http://web/x/ http://web/y/ = allowed,allowed,allowed"
[ "$health_sequences" = "$expected_health_sequences" ] || fail "the health check's redirect rule, hop by hop: $health_sequences"

check "a web server that answers the old version for a few seconds after the switch is asked again: installed"
restore_module
reset_auto_update
fake_release "v$NEXT" stale
run_update "v$NEXT"
expect_result "$NEXT" installed
expect_served "$NEXT"
expect_no_leftovers "$NEXT"

check "a web server that keeps answering the old version is rolled back after 3 tries"
restore_module
reset_auto_update
fake_release "v$NEXT" stale-forever
before=$(module_fingerprint)
started=$(date +%s)
start_update "v$NEXT"
interrupted=
for _ in $(seq 1 50); do
    interrupted=$(rolled_back)
    [ "$interrupted" != '-|-' ] && [ -n "$interrupted" ] && break
    sleep 0.1
done
[ "$interrupted" = "$NEXT|interrupted before the health check ended" ] || fail "during the switch the release was remembered as $interrupted"
[ "$(sql "SELECT IS_USED_LOCK($AUTO_UPDATE_LOCK_SQL) IS NOT NULL")" = 1 ] || fail "the update had ended when the release was remembered"
wait_for_auto_update
waited=$(($(date +%s) - started))
expect_rolled_back "$before" "the health check answered version $CURRENT instead of $NEXT \(the web server may be serving cached PHP code\)"
[ "$waited" -ge 6 ] || fail "the health check gave up after $waited s"

check "a site whose script URL is not known is not switched"
fake_release "v$NEXT"
restore_module
set_module_config "'autoUpdate' => true, 'scriptUrl' => 'http://127.0.0.1/smartcars/api/phpvms5/'"
reset_auto_update
before=$(module_fingerprint)
run_update "v$NEXT"
expect_result_like "$NEXT" '^failed: the script URL of this site is not known'
expect_site_untouched "$before"
[ "$(fake_github_hits asset)" = 0 ] || fail "the archive was downloaded"

check "an update cut off after the new api.php was in: the old version answers GET / and the next nudge, checks the new one and removes its own folder and staging"
restore_module
reset_auto_update
fake_release "v$NEXT"
run_update "v$NEXT"
expect_result "$NEXT" installed
cp -a "$PRISTINE/$CURRENT" "$MODULE_ROOT/"
staging=$(leftover_staging "$CURRENT")
for file in "${TOP_LEVEL_FILES[@]}"; do
    cp "$PRISTINE/$file" "$staging/backup/$file"
done
touch "$staging/backup/complete"
chmod -R a+rwX "$MODULE_ROOT/$CURRENT"
[ "$(served_version "?v=$CURRENT")" = "$CURRENT" ] || fail "the leftover folder does not answer as $CURRENT before the nudge"
sql "UPDATE smartCARS3_AutoUpdate SET rolledBackVersion = '$NEXT', rolledBackReason = 'interrupted before the health check ended'"
expect_served "$CURRENT"
[ "$(health_check_answer)" = "$NEXT|200" ] || fail "the health check is answered $(health_check_answer), not by $NEXT"
login 1 password >/dev/null || fail "the installed version does not sign a pilot in while the update is pending"
fake_release "v$NEXT"
run_update "v$NEXT"
expect_result "$NEXT" installed
[ "$(fake_github_hits latest)" = 0 ] || fail "the old version asked GitHub"
[ "$(rolled_back)" = '-|-' ] || fail "the installed release is still remembered as rolled back: $(rolled_back)"
expect_no_leftovers "$NEXT"
expect_served "$NEXT"
[ "$(served_version "?v=$CURRENT")" = "$NEXT" ] || fail "?v=$CURRENT still answers $(served_version "?v=$CURRENT")"
grep -qF "\$defaultVersion = '$NEXT';" "$MODULE_ROOT/api.php" || fail "the old api.php was put back"

# The state an update cut off after its api.php was in leaves: $NEXT installed, the old folder with its completed backup, and $1 as the reason.
cut_off_after_switch() {
    fake_release "v$NEXT"
    run_update "v$NEXT"
    expect_result "$NEXT" installed
    cp -a "$PRISTINE/$CURRENT" "$MODULE_ROOT/"
    staging=$(leftover_staging "$CURRENT")
    rm "$staging/release.zip"
    for file in "${TOP_LEVEL_FILES[@]}"; do
        cp -a "$PRISTINE/$file" "$staging/backup/$file"
    done
    touch "$staging/backup/complete"
    chmod -R a+rwX "$MODULE_ROOT/$CURRENT"
    sql "UPDATE smartCARS3_AutoUpdate SET rolledBackVersion = '$NEXT', rolledBackReason = '$1'"
    fake_release "v$NEXT"
}

check "an interrupted update whose new version fails the health check is rolled back"
restore_module
reset_auto_update
before=$(module_fingerprint)
cut_off_after_switch 'interrupted before the health check ended'
set_module_config "'autoUpdate' => true, 'scriptUrl' => 'http://unreachable.invalid/smartcars/api/phpvms5/'"
run_update "v$NEXT"
set_module_config "'autoUpdate' => true"
expect_rolled_back "$before" 'the health check failed: the request failed'
[ "$(fake_github_hits asset)" = 0 ] || fail "a release was downloaded during the rollback"

check "an interrupted update on a site whose script URL is no longer known is kept, with its backup and marker, until it can be checked"
restore_module
reset_auto_update
cut_off_after_switch 'interrupted before the health check ended'
set_module_config "'autoUpdate' => true, 'scriptUrl' => 'http://127.0.0.1/smartcars/api/phpvms5/'"
run_update "v$NEXT"
expect_result_like "$NEXT" '^failed: the script URL of this site is not known'
[ "$(rolled_back)" = "$NEXT|interrupted before the health check ended" ] || fail "the marker changed: $(rolled_back)"
[ -f "$staging/backup/complete" ] && [ -f "$staging/backup/api.php" ] || fail "the backup was removed: $(module_listing)"
[ "$(health_check_answer)" = "$NEXT|200" ] || fail "the installed version answers $(health_check_answer)"
expect_served "$CURRENT"
[ "$(fake_github_hits latest)" = 0 ] || fail "GitHub was asked"
set_module_config "'autoUpdate' => true"
run_update "v$NEXT"
expect_result "$NEXT" installed
[ "$(rolled_back)" = '-|-' ] || fail "the checked release is still remembered: $(rolled_back)"
expect_no_leftovers "$NEXT"
expect_served "$NEXT"

check "a rollback that cannot put the old api.php back writes the ROLLBACK FAILED marker and keeps the backup and the new folder"
restore_module
reset_auto_update
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=1&rollback=1")
[ "$answer" = '{"served":"9.9.9","isNewFolderKept":true,"isBackupKept":true}' ] || fail "the failed rollback left: $answer"
[ "$(rolled_back)" = '9.9.9|ROLLBACK FAILED: the health check answered 500' ] || fail "the marker is $(rolled_back)"
expect_result_like 9.9.9 '^ROLLBACK FAILED, version 9\.9\.9 is still served'
reset_auto_update
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=1&rollback=1&restorable=1")
[ "$answer" = '{"served":"9.9.8","isNewFolderKept":false,"isBackupKept":false}' ] || fail "the rollback left: $answer"
[ "$(rolled_back)" = '9.9.9|the health check answered 500' ] || fail "the marker is $(rolled_back)"
reset_auto_update

check "the replaced version folder loses its backup marker before anything else, and stays whole when the marker cannot go"
restore_module
reset_auto_update
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=1&retire=1&locked=1")
[ "$answer" = '{"refusal":"the backup in the folder 9.9.8 could not be retired","isRemoved":false,"isFolderKept":true,"isHandlerKept":true,"backupLeft":".htaccess,LICENSE,README.md,api.php,complete"}' ] || fail "a marker that could not be removed left: $answer"
answer=$(curl -s "$SOURCE_CHECK_URL?v=$CURRENT&release=$NEXT&dev=1&retire=1")
[ "$answer" = '{"refusal":null,"isRemoved":true,"isFolderKept":false,"isHandlerKept":false,"backupLeft":""}' ] || fail "the removal left: $answer"

check "a failed rollback keeps its backup and marker"
restore_module
reset_auto_update
cut_off_after_switch 'ROLLBACK FAILED: the health check answered 500'
run_update "v$NEXT"
expect_result_like "$NEXT" '^failed: the rollback of this release failed earlier'
[ "$(rolled_back)" = "$NEXT|ROLLBACK FAILED: the health check answered 500" ] || fail "the marker changed: $(rolled_back)"
[ -f "$staging/backup/complete" ] && [ -f "$staging/backup/api.php" ] || fail "the backup was removed: $(module_listing)"
[ "$(health_check_answer)" = "$NEXT|200" ] || fail "the installed version answers $(health_check_answer)"
expect_served "$CURRENT"
[ "$(fake_github_hits latest)" = 0 ] || fail "GitHub was asked"

check "an interrupted update whose new version cannot answer at all: the old version answers the probe and the nudge, and rolls it back"
restore_module
reset_auto_update
before=$(module_fingerprint)
cut_off_after_switch 'interrupted before the health check ended'
printf '<?php\nsmartcarsBrokenRelease();\n' > "$MODULE_ROOT/$NEXT/handlers/phpvms5/environment.php"
[ "$(health_check_answer)" = '-|500' ] || fail "the broken release answers its health check with $(health_check_answer)"
request GET /
expect_status 200
expect_json .apiVersion "$CURRENT"
expect_json '.capabilities | index("auto-update") != null' true
run_update "v$NEXT"
expect_rolled_back "$before" 'the health check answered 500$'
[ "$(fake_github_hits latest)" = 0 ] || fail "GitHub was asked during the rollback"
[ "$(fake_github_hits asset)" = 0 ] || fail "a release was downloaded during the rollback"
login 1 password >/dev/null || fail "the rolled-back version does not sign a pilot in"

check "an interrupted update whose rollback marker was cleared: the old version still checks the new one before removing the backup"
restore_module
reset_auto_update
before=$(module_fingerprint)
cut_off_after_switch 'interrupted before the health check ended'
reset_auto_update
printf '<?php\nsmartcarsBrokenRelease();\n' > "$MODULE_ROOT/$NEXT/handlers/phpvms5/environment.php"
run_update "v$NEXT"
expect_rolled_back "$before" 'the health check answered 500$'

check "after a failed rollback, the new release copied by hand with the old version's folder deleted and the marker cleared is kept"
restore_module
reset_auto_update
cut_off_after_switch 'ROLLBACK FAILED: the health check answered 500'
rm -rf "${MODULE_ROOT:?}/$CURRENT"
sql 'UPDATE smartCARS3_AutoUpdate SET rolledBackVersion = NULL, rolledBackReason = NULL WHERE id = 1'
expect_served "$NEXT"
run_update "v$NEXT"
expect_result "$NEXT" 'skipped: already installed'
expect_no_leftovers "$NEXT"
expect_served "$NEXT"

# The state of cut_off_after_switch changed by $1, a command: api.php must not send GET / or the nudge to the old version,
# and the installed version's own next nudge checks it and removes the old folder.
expect_not_routed_to_old() {
    restore_module
    reset_auto_update
    cut_off_after_switch 'interrupted before the health check ended'
    eval "$1"
    expect_served "$NEXT"
    run_update "v$NEXT"
    expect_result "$NEXT" 'skipped: already installed'
    [ "$(rolled_back)" = '-|-' ] || fail "the installed release is still remembered as rolled back: $(rolled_back)"
    expect_no_leftovers "$NEXT"
    expect_served "$NEXT"
}

check "a staging without its completed backup (as an old version killed just after retiring it leaves) is not routed to: the installed version cleans up"
expect_not_routed_to_old 'rm "$staging/backup/complete"'

backup_serves_another_version() {
    sed -i "s/\$defaultVersion = '$CURRENT';/\$defaultVersion = '$LOWER_VERSION';/" "$staging/backup/api.php"
}

check "a backup whose api.php serves another version is not routed to: the installed version cleans up"
expect_not_routed_to_old backup_serves_another_version

check "an old version folder without its module.php or its capabilities.php is not routed to: the installed version checks and cleans up"
expect_not_routed_to_old 'rm "$MODULE_ROOT/$CURRENT/handlers/phpvms5/assets/module.php"'
expect_not_routed_to_old 'rm "$MODULE_ROOT/$CURRENT/handlers/phpvms5/assets/capabilities.php"'

check "the recovery does not roll back into a folder that cannot run"
restore_module
reset_auto_update
cut_off_after_switch 'interrupted before the health check ended'
rm "$MODULE_ROOT/$CURRENT/handlers/phpvms5/assets/capabilities.php"
set_module_config "'autoUpdate' => true, 'scriptUrl' => 'http://unreachable.invalid/smartcars/api/phpvms5/'"
run_update "v$NEXT"
set_module_config "'autoUpdate' => true"
expect_log "the backup in the folder $CURRENT is not used, that version cannot run"
expect_result "$NEXT" 'skipped: already installed'
[ "$(rolled_back)" = '-|-' ] || fail "the release is still remembered as rolled back: $(rolled_back)"
expect_no_leftovers "$NEXT"
expect_served "$NEXT"
grep -qF "\$defaultVersion = '$NEXT';" "$MODULE_ROOT/api.php" || fail "the old api.php was put back"

check "with a second, unservable version folder holding a backup, the routed old version still recovers from its own backup"
restore_module
reset_auto_update
cut_off_after_switch 'interrupted before the health check ended'
cp -a "$PRISTINE/$CURRENT" "$MODULE_ROOT/$LOWER_VERSION"
rm "$MODULE_ROOT/$LOWER_VERSION/handlers/phpvms5/assets/module.php"
lower_staging="$MODULE_ROOT/$LOWER_VERSION/.update-00000000000000ff"
mkdir -p "$lower_staging/backup"
sed "s/\$defaultVersion = '$CURRENT';/\$defaultVersion = '$LOWER_VERSION';/" "$PRISTINE/api.php" > "$lower_staging/backup/api.php"
touch "$lower_staging/backup/complete"
chmod -R a+rwX "$MODULE_ROOT/$LOWER_VERSION"
expect_served "$CURRENT"
run_update "v$NEXT"
expect_result "$NEXT" installed
[ ! -e "$MODULE_ROOT/$CURRENT" ] || fail "the old version folder was kept: $(module_listing)"
fake_release "v$NEXT"
run_update "v$NEXT"
expect_result "$NEXT" 'skipped: already installed'
expect_no_leftovers "$NEXT"

check "an update cut off before the new api.php was in: the next nudge puts the replaced files back and removes the new folder"
restore_module
reset_auto_update
fake_github
before=$(module_fingerprint)
cp -a "$PRISTINE/$CURRENT" "$MODULE_ROOT/$NEXT"
staging=$(leftover_staging "$CURRENT")
for file in "${TOP_LEVEL_FILES[@]}"; do
    cp -a "$PRISTINE/$file" "$staging/backup/$file"
done
touch "$staging/backup/complete"
echo 'the new readme' > "$MODULE_ROOT/README.md"
echo '<?php return array();' > "$MODULE_ROOT/smartcars-config.sample.php"
echo 'the new licence' > "$MODULE_ROOT/LICENSE"
chmod -R a+rwX "$MODULE_ROOT/$CURRENT" "$MODULE_ROOT/$NEXT"
run_update
expect_result - 'skipped: no release published'
expect_site_untouched "$before"

check "a backup that was never completed is not put back"
restore_module
reset_auto_update
fake_github
before=$(module_fingerprint)
staging=$(leftover_staging "$CURRENT")
echo '<?php // half a file' > "$staging/backup/api.php"
echo 'half a readme' > "$staging/backup/README.md.tmp"
chmod -R a+rwX "$MODULE_ROOT/$CURRENT"
run_update
expect_result - 'skipped: no release published'
expect_site_untouched "$before"

check "leftovers are removed before a release is installed over them"
restore_module
reset_auto_update
fake_release "v$NEXT"
cp -a "$PRISTINE/$CURRENT" "$MODULE_ROOT/$NEXT"
echo 'stale' > "$MODULE_ROOT/$NEXT/stale.txt"
cp -a "$PRISTINE/$CURRENT" "$MODULE_ROOT/$LOWER_VERSION"
leftover_staging "$CURRENT" > /dev/null
chmod -R a+rwX "$MODULE_ROOT/$CURRENT" "$MODULE_ROOT/$NEXT" "$MODULE_ROOT/$LOWER_VERSION"
run_update "v$NEXT"
expect_result "$NEXT" installed
expect_served "$NEXT"
expect_no_leftovers "$NEXT"
[ ! -e "$MODULE_ROOT/$NEXT/stale.txt" ] || fail "the release was installed over a leftover folder"

check "a nudge sent to a leftover version does not update: only the installed version does"
restore_module
reset_auto_update
fake_release "v$NEXT"
cp -a "$PRISTINE/$CURRENT" "$MODULE_ROOT/$LOWER_VERSION"
chmod -R a+rwX "$MODULE_ROOT/$LOWER_VERSION"
body='{"reason":"daily","tag":null}'
sign_nudge "$body"
request POST "auto-update?v=$LOWER_VERSION" "$body" "" "${NUDGE_HEADERS[@]}"
expect_status 202
wait_for_auto_update
expect_result - "failed: version $LOWER_VERSION was asked to update while $CURRENT is installed"
expect_served "$CURRENT"
[ "$(fake_github_hits latest)" = 0 ] || fail "the leftover version asked GitHub"

check "a version folder with a folder the web server cannot write: not listed, a nudge answers unsupported, nothing changes"
restore_module
reset_auto_update
fake_release "v$NEXT"
curl -s "$LOCKED_MODULE_URL?do=make" | jq -e '.entries > 50' > /dev/null || fail "the locked copy of the module could not be made"
[ "$(MODULE_URL="$LOCKED_URL" served_version)" = "$CURRENT" ] || fail "the locked copy of the module does not answer"
[ "$(curl -s "$LOCKED_URL/" | jq -r '.capabilities | index("auto-update") != null')" = true ] || fail "auto-update is not listed while every folder is writable"
curl -s "$LOCKED_MODULE_URL?do=lock&v=$CURRENT" | jq -e '.isDone' > /dev/null || fail "the folder could not be locked"
before=$(curl -s "$LOCKED_MODULE_URL?do=fingerprint")
[ "$(curl -s "$LOCKED_URL/" | jq -r '.capabilities | index("auto-update") != null')" = false ] || fail "auto-update is listed with a folder that cannot be written"
body='{"reason":"daily","tag":null}'
sign_nudge "$body"
MODULE_URL="$LOCKED_URL" request POST auto-update "$body" "" "${NUDGE_HEADERS[@]}"
expect_status 200
expect_json .message 'Auto-update is not supported on this server (not_writable)'
expect_result - 'unsupported (not_writable)'
[ "$(fake_github_hits latest)" = 0 ] || fail "GitHub was asked"
[ "$(curl -s "$LOCKED_MODULE_URL?do=fingerprint")" = "$before" ] || fail "the locked copy of the module changed"

check "a version folder with a folder the web server cannot list: not listed, a nudge answers unsupported, nothing changes"
reset_auto_update
curl -s "$LOCKED_MODULE_URL?do=unlock&v=$CURRENT" | jq -e '.isDone' > /dev/null || fail "the folder could not be unlocked"
curl -s "$LOCKED_MODULE_URL?do=lock&mode=unlistable&v=$CURRENT" | jq -e '.isDone' > /dev/null || fail "the folder could not be made unlistable"
before=$(curl -s "$LOCKED_MODULE_URL?do=fingerprint")
[ "$(curl -s "$LOCKED_URL/" | jq -r '.capabilities | index("auto-update") != null')" = false ] || fail "auto-update is listed with a folder that cannot be listed"
sign_nudge "$body"
MODULE_URL="$LOCKED_URL" request POST auto-update "$body" "" "${NUDGE_HEADERS[@]}"
expect_status 200
expect_json .message 'Auto-update is not supported on this server (not_writable)'
expect_result - 'unsupported (not_writable)'
[ "$(fake_github_hits latest)" = 0 ] || fail "GitHub was asked"
[ "$(curl -s "$LOCKED_MODULE_URL?do=fingerprint")" = "$before" ] || fail "the locked copy of the module changed"

check "a folder that stops being writable after the nudge was accepted: the update fails before the download, nothing changes"
reset_auto_update
curl -s "$LOCKED_MODULE_URL?do=unlock&v=$CURRENT" | jq -e '.isDone' > /dev/null || fail "the folder could not be unlocked"
before=$(curl -s "$LOCKED_MODULE_URL?do=fingerprint")
fake_github "$(jq -nc --arg tag "v$NEXT" '{latest: [{tag: $tag}], delaySec: 3}')"
sign_nudge "$body"
MODULE_URL="$LOCKED_URL" request POST auto-update "$body" "" "${NUDGE_HEADERS[@]}"
expect_status 202
curl -s "$LOCKED_MODULE_URL?do=lock&v=$CURRENT" | jq -e '.isDone' > /dev/null || fail "the folder could not be locked"
wait_for_auto_update
expect_result "$NEXT" "failed: a folder inside $CURRENT/ is not writable by the web server, so that version could not be removed after the update"
[ "$(fake_github_hits asset)" = 0 ] || fail "the archive was downloaded"
curl -s "$LOCKED_MODULE_URL?do=unlock&v=$CURRENT" > /dev/null
[ "$(curl -s "$LOCKED_MODULE_URL?do=fingerprint")" = "$before" ] || fail "the locked copy of the module changed"
[ "$(MODULE_URL="$LOCKED_URL" served_version)" = "$CURRENT" ] || fail "the locked copy serves $(MODULE_URL="$LOCKED_URL" served_version)"
[ "$(rolled_back)" = '-|-' ] || fail "the release was remembered as rolled back: $(rolled_back)"

restore_module
reset_auto_update
fake_github
