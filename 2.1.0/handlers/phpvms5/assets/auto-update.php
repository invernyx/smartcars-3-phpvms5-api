<?php
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/analyses.php';
require_once __DIR__ . '/locks.php';

define('AUTO_UPDATE_TABLE', 'smartCARS3_AutoUpdate');
define('AUTO_UPDATE_ROW_ID', 1);
define('AUTO_UPDATE_LOCK', 'auto_update');
define('AUTO_UPDATE_TIME_LIMIT_SEC', 600);
define('AUTO_UPDATE_VERSION_MAX_LENGTH', 16);
define('AUTO_UPDATE_TEXT_MAX_LENGTH', 255);
define('AUTO_UPDATE_UNSUPPORTED_OPENSSL', 'openssl');
define('AUTO_UPDATE_UNSUPPORTED_ZIP', 'zip');
define('AUTO_UPDATE_UNSUPPORTED_NOT_WRITABLE', 'not_writable');
define('NUDGE_MAX_CLOCK_SKEW_SEC', 300);
define('NUDGE_COOLDOWN_SEC', 3600);
define('NUDGE_MAX_TAG_LENGTH', 100);
define('NUDGE_TEST_KEY_FILE', 'smartcars-nudge-test-key.pem');
const AUTO_UPDATE_TOP_LEVEL_FILES = array('api.php', '.htaccess', 'LICENSE', 'README.md', 'smartcars-config.sample.php');

function moduleRootFolder()
{
    return dirname(__DIR__, 4);
}

// Read from api.php on disk rather than from the request that runs: once an update has switched api.php,
// the file serves the new version while the request that switched it still runs the old code.
function installedModuleVersion()
{
    $apiPath = moduleRootFolder() . '/api.php';
    $code = is_file($apiPath) ? file_get_contents($apiPath) : false;
    if (!is_string($code) || preg_match('/\$defaultVersion = \'([0-9]+\.[0-9]+\.[0-9]+)\';/', $code, $match) !== 1) {
        return null;
    }
    return $match[1];
}

function autoUpdateUnsupportedReason()
{
    if (!function_exists('openssl_verify')) {
        return AUTO_UPDATE_UNSUPPORTED_OPENSSL;
    }
    if (!class_exists('ZipArchive')) {
        return AUTO_UPDATE_UNSUPPORTED_ZIP;
    }
    $root = moduleRootFolder();
    $version = installedModuleVersion();
    $paths = array($root, $root . '/' . ($version === null ? basename(dirname(__DIR__, 3)) : $version));
    foreach (AUTO_UPDATE_TOP_LEVEL_FILES as $file) {
        if (file_exists($root . '/' . $file)) {
            $paths[] = $root . '/' . $file;
        }
    }
    foreach ($paths as $path) {
        if (!is_writable($path)) {
            return AUTO_UPDATE_UNSUPPORTED_NOT_WRITABLE;
        }
    }
    return null;
}

function canAutoUpdate()
{
    return autoUpdateEnabled() && autoUpdateUnsupportedReason() === null;
}

// The dev site mounts a test key beside smartcars-config.php, trusted there only (isDevSite), as for analyses.
function nudgePublicKeys()
{
    $keys = ANALYSIS_PUBLIC_KEYS;
    $testKeyPath = moduleRootFolder() . '/' . NUDGE_TEST_KEY_FILE;
    if (isDevSite() && is_file($testKeyPath)) {
        $pem = file_get_contents($testKeyPath);
        if (is_string($pem) && $pem !== '') {
            error_log('smartCARS: the nudge test key ' . NUDGE_TEST_KEY_FILE . ' is trusted on this dev site');
            $keys[] = $pem;
        }
    }
    return $keys;
}

// All digits, never looser: the same keys sign flight analyses as smartcars-analysis-v1.<payload>, so a
// timestamp that could hold other characters would let such a signature pass as a nudge.
function isNudgeTimestamp($timestamp)
{
    return is_string($timestamp) && preg_match('/\A[0-9]{1,12}\z/', $timestamp) === 1;
}

function isNudgeTimestampFresh($timestamp, $now)
{
    return isNudgeTimestamp($timestamp) && abs($now - intval($timestamp)) <= NUDGE_MAX_CLOCK_SKEW_SEC;
}

function nudgeSignatureVerifies($timestamp, $rawBody, $signature, $publicKeys = null)
{
    if (!isNudgeTimestamp($timestamp) || !is_string($rawBody) || !is_string($signature) || $signature === '') {
        return false;
    }
    if (!function_exists('openssl_verify')) {
        return false;
    }
    return analysisSignatureVerifies($timestamp . '.' . $rawBody, $signature, $publicKeys === null ? nudgePublicKeys() : $publicKeys);
}

function nudgeTagHint($rawBody)
{
    $body = json_decode($rawBody, true);
    $tag = is_array($body) && isset($body['tag']) ? $body['tag'] : null;
    return is_string($tag) && strlen($tag) <= NUDGE_MAX_TAG_LENGTH ? $tag : null;
}

function autoUpdateFetch(Database $database, $statement, $parameters = array())
{
    $rows = $database->fetch($statement, $parameters);
    if ($rows === null) {
        throw new RuntimeException('The auto-update state could not be read');
    }
    return $rows;
}

function autoUpdateExecute(Database $database, $statement, $parameters = array())
{
    $result = $database->execute($statement, $parameters);
    if ($result !== true) {
        throw new RuntimeException('The auto-update state could not be written');
    }
}

function autoUpdateText($text, $maxLength)
{
    return $text === null ? null : substr((string) $text, 0, $maxLength);
}

function recordAutoUpdateResult(Database $database, $version, $result)
{
    autoUpdateExecute(
        $database,
        'INSERT INTO ' . AUTO_UPDATE_TABLE . ' (id, lastResultAt, lastResultVersion, lastResult) VALUES (?, ?, ?, ?)'
            . ' ON DUPLICATE KEY UPDATE lastResultAt = VALUES(lastResultAt), lastResultVersion = VALUES(lastResultVersion), lastResult = VALUES(lastResult)',
        array(AUTO_UPDATE_ROW_ID, time(), autoUpdateText($version, AUTO_UPDATE_VERSION_MAX_LENGTH), autoUpdateText($result, AUTO_UPDATE_TEXT_MAX_LENGTH))
    );
}

function releaseAutoUpdateLock(Database $database)
{
    $database->fetch('SELECT RELEASE_LOCK(?)', array(moduleLockName(AUTO_UPDATE_LOCK)));
}

/**
 * True when this nudge may start an update: no other update runs and the last nudge whose signature passed
 * is an hour old. The lock is then held until releaseAutoUpdateLock or the end of the request, so a nudge
 * that arrives during the update is refused too.
 */
function claimNudge(Database $database)
{
    $lock = autoUpdateFetch($database, 'SELECT GET_LOCK(?, 0) AS isObtained', array(moduleLockName(AUTO_UPDATE_LOCK)));
    if (intval($lock[0]['isObtained']) !== 1) {
        return false;
    }
    try {
        $now = time();
        $rows = autoUpdateFetch($database, 'SELECT lastNudgeAt FROM ' . AUTO_UPDATE_TABLE . ' WHERE id = ?', array(AUTO_UPDATE_ROW_ID));
        if ($rows !== array() && $rows[0]['lastNudgeAt'] !== null && $now - intval($rows[0]['lastNudgeAt']) < NUDGE_COOLDOWN_SEC) {
            releaseAutoUpdateLock($database);
            return false;
        }
        autoUpdateExecute(
            $database,
            'INSERT INTO ' . AUTO_UPDATE_TABLE . ' (id, lastNudgeAt) VALUES (?, ?) ON DUPLICATE KEY UPDATE lastNudgeAt = VALUES(lastNudgeAt)',
            array(AUTO_UPDATE_ROW_ID, $now)
        );
    } catch (Throwable $e) {
        releaseAutoUpdateLock($database);
        throw $e;
    }
    return true;
}

/**
 * Sends the 202 and lets the request go on without the caller. Where the server cannot detach the response
 * (some mod_php setups) the caller waits for the update instead.
 */
function answerNudgeAndDetach()
{
    $body = json_encode(array('message' => 'Update started'));
    ignore_user_abort(true);
    // @ here and below: a host that forbids the change warns; the defaults then apply.
    @set_time_limit(AUTO_UPDATE_TIME_LIMIT_SEC);
    // Compression would change the length the Content-Length below announces.
    @ini_set('zlib.output_compression', '0');
    if (function_exists('apache_setenv')) {
        @apache_setenv('no-gzip', '1');
    }
    http_response_code(202);
    header('Connection: close');
    header('Content-Length: ' . strlen($body));
    echo $body;
    while (ob_get_level() > 0) {
        // A buffer started without the removable flag cannot be ended; flush() below still sends what is out.
        if (!@ob_end_flush()) {
            break;
        }
    }
    flush();
    if (function_exists('fastcgi_finish_request')) {
        fastcgi_finish_request();
    }
}

function runAutoUpdate(Database $database, $tagHint)
{
    error_log('smartCARS: auto-update started');
    recordAutoUpdateResult($database, null, 'started');
}
