#!/usr/bin/env bash
set -euo pipefail

PHPVMS_REPO=DavidJClark/phpvms_5.5.x
PHPVMS_COMMIT=91eaf197c622b296d8090f7c307a32bf2bcdc7c4

DEV_DIR="$(cd "$(dirname "$0")" && pwd)"
STATE_DIR="$DEV_DIR/.phpvms"
SITE_DIR="$STATE_DIR/site"
COMPOSE=(docker compose -f "$DEV_DIR/docker-compose.yml")

if [ ! -f "$SITE_DIR/core/codon.config.php" ]; then
    echo "Fetching phpVMS $PHPVMS_REPO@$PHPVMS_COMMIT"
    mkdir -p "$SITE_DIR"
    curl -fsSL "https://codeload.github.com/$PHPVMS_REPO/tar.gz/$PHPVMS_COMMIT" \
        | tar -xz -C "$SITE_DIR" --strip-components=1
fi

mkdir -p "$STATE_DIR/overrides" "$STATE_DIR/logs" "$STATE_DIR/releases" "$SITE_DIR/smartcars"
# The web server writes the PHP error log there as another user.
chmod a+rwx "$STATE_DIR/logs"

# Compose would create a folder in place of a missing key file.
if [ ! -f "$DEV_DIR/airline-test-private.pem" ] || [ ! -f "$DEV_DIR/airline-test-key.pem" ]; then
    "$DEV_DIR/make-airline-test-key.sh"
fi

if [ ! -f "$DEV_DIR/nudge-test-private.pem" ] || [ ! -f "$DEV_DIR/nudge-test-key.pem" ]; then
    "$DEV_DIR/make-nudge-test-key.sh"
fi

# A web container made before the module was copied holds mount points in the module folder, which the copy replaces.
"${COMPOSE[@]}" rm --stop --force web
"$DEV_DIR/sync-module.sh"
# The read-only copy of the module folder cannot get a mount point made inside it.
touch "$SITE_DIR/smartcars/smartcars-nudge-test-key.pem"

cat > "$SITE_DIR/core/local.config.php" <<'PHP'
<?php
Config::Set('DEBUG_MODE', false);
Config::Set('DEBUG_LEVEL', 1);
Config::Set('ERROR_LEVEL', E_ALL);

define('DBASE_USER', 'phpvms');
define('DBASE_PASS', 'phpvms');
define('DBASE_NAME', 'phpvms');
define('DBASE_SERVER', 'db');
define('DBASE_TYPE', 'mysqli');

define('TABLE_PREFIX', 'phpvms_');

define('SITE_URL', 'http://web');

Config::Set('PAGE_ENCODING', 'UTF-8');
Config::Set('URL_REWRITE', false);
Config::Set('USE_CRON', true);
Config::Set('CHECK_RELEASE_VERSION', false);
Config::Set('CHECK_BETA_VERSION', false);

// phpVMS core raises notices on every request, and warnings on PHP 7.4; drop those so the module's own notices and warnings are the ones that reach the checks.
set_error_handler(function ($level, $message, $file) {
    $isCoreFile = strpos($file, '/var/www/html/smartcars/') !== 0;
    return $isCoreFile && in_array($level, array(E_NOTICE, E_STRICT, E_DEPRECATED, E_USER_NOTICE, E_USER_DEPRECATED, E_WARNING, E_USER_WARNING), true);
});

// The module trusts its test key files only where this is true; a check turns it off with the live-site file (dev/checks/lib.sh).
define('SMARTCARS_DEV_SITE', !file_exists('/var/www/overrides/live-site'));

// The module's updater reads releases from the fake GitHub the checks drive (dev/checks/fake-github.php), only where SMARTCARS_DEV_SITE is true.
define('SMARTCARS_DEV_RELEASE_SOURCE', 'http://web/smartcars-dev/fake-github.php/repos/invernyx/smartcars-3-phpvms5-api/releases/latest');

// The checks read the module's log lines from this file (dev/checks/lib.sh expect_log).
ini_set('log_errors', '1');
ini_set('error_log', '/var/www/logs/php-error.log');

// Written by dev/checks/lib.sh set_config; loaded last so it wins over app.config.php and the lines above.
if (file_exists('/var/www/overrides/overrides.php')) {
    include '/var/www/overrides/overrides.php';
}
PHP

"${COMPOSE[@]}" up -d --build --wait web
echo "phpVMS is up at http://localhost:${WEB_PORT:-8085}/, the module at http://localhost:${WEB_PORT:-8085}/smartcars/api/phpvms5/"
