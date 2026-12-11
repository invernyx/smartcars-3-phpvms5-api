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

mkdir -p "$STATE_DIR/overrides" "$SITE_DIR/smartcars"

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

// Written by dev/checks/lib.sh set_config; loaded last so it wins over app.config.php and the lines above.
if (file_exists('/var/www/overrides/overrides.php')) {
    include '/var/www/overrides/overrides.php';
}
PHP

"${COMPOSE[@]}" up -d --build --wait web
echo "phpVMS is up at http://localhost:${WEB_PORT:-8085}/, the module at http://localhost:${WEB_PORT:-8085}/smartcars/api/phpvms5/"
