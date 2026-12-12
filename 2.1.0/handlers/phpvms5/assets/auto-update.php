<?php
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/analyses.php';
require_once __DIR__ . '/locks.php';
require_once __DIR__ . '/signed-requests.php';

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
define('AUTO_UPDATE_REPOSITORY', 'invernyx/smartcars-3-phpvms5-api');
define('AUTO_UPDATE_DEV_SOURCE_CONSTANT', 'SMARTCARS_DEV_RELEASE_SOURCE');
define('AUTO_UPDATE_ASSET_PREFIX', 'smartcars-phpvms5-api-');
define('AUTO_UPDATE_USER_AGENT', 'smartcars-phpvms5-api');
define('AUTO_UPDATE_HANDLER', 'phpvms5');
define('AUTO_UPDATE_VERSION_PATTERN', '[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}');
define('AUTO_UPDATE_MAX_ARCHIVE_BYTES', 10485760);
define('AUTO_UPDATE_MAX_UNPACKED_BYTES', 52428800);
define('AUTO_UPDATE_MAX_ENTRIES', 2000);
define('AUTO_UPDATE_MAX_JSON_BYTES', 1048576);
define('AUTO_UPDATE_MAX_SOURCE_REDIRECTS', 5);
define('AUTO_UPDATE_MAX_HEALTH_REDIRECTS', 3);
define('AUTO_UPDATE_CONNECT_TIMEOUT_SEC', 10);
define('AUTO_UPDATE_RELEASE_TIMEOUT_SEC', 10);
define('AUTO_UPDATE_DOWNLOAD_TIMEOUT_SEC', 60);
define('AUTO_UPDATE_HEALTH_TIMEOUT_SEC', 10);
define('AUTO_UPDATE_HEALTH_ATTEMPTS', 3);
define('AUTO_UPDATE_HEALTH_RETRY_SEC', 3);
define('AUTO_UPDATE_STALE_RETRY_SEC', 5);
define('AUTO_UPDATE_STAGING_PREFIX', '.update-');
define('AUTO_UPDATE_BACKUP_COMPLETE_FILE', 'complete');
define('AUTO_UPDATE_COPY_CHUNK_BYTES', 65536);
define('AUTO_UPDATE_UNIX_FILE_TYPE_MASK', 0170000);
define('AUTO_UPDATE_UNIX_REGULAR_FILE', 0100000);
define('AUTO_UPDATE_UNIX_FOLDER', 0040000);
const AUTO_UPDATE_REDIRECT_STATUSES = array(301, 302, 303, 307, 308);
const AUTO_UPDATE_SOURCE_DOMAINS = array('github.com', 'githubusercontent.com');

/**
 * A reason the update stopped, safe to record and to log: it never holds an address, a header or a body.
 */
class AutoUpdateFailure extends RuntimeException
{
}

function moduleRootFolder()
{
    return dirname(__DIR__, 4);
}

// Read from api.php on disk rather than from the request that runs: once an update has switched api.php,
// the file serves the new version while the request that switched it still runs the old code.
function installedModuleVersion()
{
    return apiFileVersion(moduleRootFolder() . '/api.php');
}

function apiFileVersion($apiPath)
{
    $code = is_file($apiPath) ? file_get_contents($apiPath) : false;
    if (!is_string($code) || preg_match('/\$defaultVersion = \'(' . AUTO_UPDATE_VERSION_PATTERN . ')\';/', $code, $match) !== 1) {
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

function recordAutoUpdateResult(Database &$database, $version, $result, array $otherValues = array())
{
    $values = array(
        'lastResultAt' => time(),
        'lastResultVersion' => autoUpdateText($version, AUTO_UPDATE_VERSION_MAX_LENGTH),
        'lastResult' => autoUpdateText($result, AUTO_UPDATE_TEXT_MAX_LENGTH),
    );
    autoUpdateSaveState($database, array_merge($values, $otherValues));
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

/**
 * Runs the work on the request's connection, and once more on a new one when that fails: a host can close
 * a connection left idle during the download (wait_timeout), and the result must still be written.
 */
function autoUpdateOnLiveConnection(Database &$database, callable $work)
{
    try {
        return $work($database);
    } catch (Throwable $e) {
        $database = new Database(dbName, dbHost, dbUsername, dbPassword);
        return $work($database);
    }
}

function autoUpdateSaveState(Database &$database, array $values)
{
    $columns = array_keys($values);
    $updates = array();
    foreach ($columns as $column) {
        $updates[] = $column . ' = VALUES(' . $column . ')';
    }
    $statement = 'INSERT INTO ' . AUTO_UPDATE_TABLE . ' (id, ' . implode(', ', $columns) . ') VALUES (?' . str_repeat(', ?', count($columns)) . ')'
        . ' ON DUPLICATE KEY UPDATE ' . implode(', ', $updates);
    $parameters = array_merge(array(AUTO_UPDATE_ROW_ID), array_values($values));
    autoUpdateOnLiveConnection($database, function (Database $connection) use ($statement, $parameters) {
        autoUpdateExecute($connection, $statement, $parameters);
    });
}

function autoUpdateFinish(Database &$database, $version, $result, array $otherValues = array())
{
    error_log('smartCARS: auto-update: ' . $result . ($version === null ? '' : ' (release ' . $version . ')'));
    try {
        recordAutoUpdateResult($database, $version, $result, $otherValues);
    } catch (Throwable $e) {
        // The class only: a message could quote the statement's values or the database's address.
        error_log('smartCARS: the auto-update result could not be recorded: ' . get_class($e));
    }
}

function autoUpdateRolledBackRelease(Database &$database)
{
    $rows = autoUpdateOnLiveConnection($database, function (Database $connection) {
        return autoUpdateFetch($connection, 'SELECT rolledBackVersion, rolledBackReason FROM ' . AUTO_UPDATE_TABLE . ' WHERE id = ?', array(AUTO_UPDATE_ROW_ID));
    });
    return $rows === array() ? array('rolledBackVersion' => null, 'rolledBackReason' => null) : $rows[0];
}

/**
 * The scheme, host and port of an http or https address, null for anything else. Stricter than a browser:
 * an address two readers could take differently (user info, a backslash, a host that is not a plain name)
 * has no parts, so it is never fetched.
 */
function autoUpdateUrlParts($url)
{
    if (!is_string($url) || preg_match('/\A(https?):\/\/([A-Za-z0-9._-]+)(?::([0-9]{1,5}))?(?:[\/?#][\x21-\x7e]*)?\z/', $url, $match) !== 1) {
        return null;
    }
    $port = isset($match[3]) && $match[3] !== '' ? intval($match[3]) : ($match[1] === 'https' ? 443 : 80);
    return array('scheme' => $match[1], 'host' => lowerAscii($match[2]), 'port' => $port);
}

// Only the dev site's local.config.php (dev/setup.sh) defines the constant, and only a dev site honours it:
// everywhere else the releases come from GitHub and nothing a site holds can name another source.
function autoUpdateDevSourceUrl()
{
    if (!isDevSite() || !defined(AUTO_UPDATE_DEV_SOURCE_CONSTANT)) {
        return null;
    }
    $url = constant(AUTO_UPDATE_DEV_SOURCE_CONSTANT);
    return autoUpdateUrlParts($url) === null ? null : $url;
}

function autoUpdateReleaseUrl()
{
    $devUrl = autoUpdateDevSourceUrl();
    return $devUrl !== null ? $devUrl : 'https://api.github.com/repos/' . AUTO_UPDATE_REPOSITORY . '/releases/latest';
}

function isAutoUpdateSourceUrl($url)
{
    $parts = autoUpdateUrlParts($url);
    if ($parts === null) {
        return false;
    }
    if ($parts['scheme'] === 'https' && $parts['port'] === 443) {
        foreach (AUTO_UPDATE_SOURCE_DOMAINS as $domain) {
            if ($parts['host'] === $domain || substr($parts['host'], -strlen($domain) - 1) === '.' . $domain) {
                return true;
            }
        }
    }
    $devUrl = autoUpdateDevSourceUrl();
    return $devUrl !== null && autoUpdateUrlParts($devUrl) === $parts;
}

function autoUpdateRedirectTarget($url, $location)
{
    if (preg_match('/\Ahttps?:\/\//', $location) === 1) {
        return $location;
    }
    if (preg_match('/\A\/(?!\/)/', $location) === 1 && preg_match('/\Ahttps?:\/\/[^\/?#]+/', $url, $origin) === 1) {
        return $origin[0] . $location;
    }
    return null;
}

function autoUpdateCurlRequest($url, $accept, $timeoutSec, $maxBytes, $sink)
{
    $location = null;
    $received = 0;
    $isTooLarge = false;
    $curl = curl_init();
    curl_setopt_array($curl, array(
        CURLOPT_URL => $url,
        CURLOPT_HTTPHEADER => array('Accept: ' . $accept),
        CURLOPT_USERAGENT => AUTO_UPDATE_USER_AGENT,
        CURLOPT_FOLLOWLOCATION => false,
        CURLOPT_PROTOCOLS => CURLPROTO_HTTP | CURLPROTO_HTTPS,
        CURLOPT_SSL_VERIFYPEER => true,
        CURLOPT_SSL_VERIFYHOST => 2,
        CURLOPT_CONNECTTIMEOUT => min(AUTO_UPDATE_CONNECT_TIMEOUT_SEC, $timeoutSec),
        CURLOPT_TIMEOUT => $timeoutSec,
        CURLOPT_NOSIGNAL => true,
        CURLOPT_HEADERFUNCTION => function ($curl, $line) use (&$location) {
            if (preg_match('/\ALocation:\s*(.*?)\s*\z/i', $line, $match) === 1) {
                $location = $match[1];
            }
            return strlen($line);
        },
        CURLOPT_WRITEFUNCTION => function ($curl, $chunk) use ($sink, $maxBytes, &$received, &$isTooLarge) {
            $received += strlen($chunk);
            if ($received > $maxBytes) {
                $isTooLarge = true;
                return 0;
            }
            return fwrite($sink, $chunk);
        },
    ));
    $isDone = curl_exec($curl);
    $errorNumber = curl_errno($curl);
    $status = intval(curl_getinfo($curl, CURLINFO_HTTP_CODE));
    curl_close($curl);
    if ($isTooLarge) {
        throw new AutoUpdateFailure('the answer is larger than ' . $maxBytes . ' bytes');
    }
    if ($isDone === false) {
        // The number only: curl's message can name the address.
        throw new AutoUpdateFailure('the request failed (curl error ' . $errorNumber . ')');
    }
    return array('status' => $status, 'location' => $location);
}

function autoUpdateStreamRequest($url, $accept, $timeoutSec, $maxBytes, $sink)
{
    $context = stream_context_create(array(
        'http' => array(
            'method' => 'GET',
            'header' => 'Accept: ' . $accept . "\r\nUser-Agent: " . AUTO_UPDATE_USER_AGENT . "\r\nConnection: close\r\n",
            'timeout' => $timeoutSec,
            'follow_location' => 0,
            'ignore_errors' => true,
        ),
        'ssl' => array('verify_peer' => true, 'verify_peer_name' => true, 'allow_self_signed' => false),
    ));
    // @: a failed connection warns with the address in its text; the false it answers is handled.
    $source = @fopen($url, 'rb', false, $context);
    if ($source === false) {
        throw new AutoUpdateFailure('the request failed');
    }
    try {
        $status = 0;
        $location = null;
        $meta = stream_get_meta_data($source);
        foreach (isset($meta['wrapper_data']) && is_array($meta['wrapper_data']) ? $meta['wrapper_data'] : array() as $line) {
            if (preg_match('/\AHTTP\/[0-9.]+\s+([0-9]{3})/', $line, $match) === 1) {
                $status = intval($match[1]);
                $location = null;
            } else if (preg_match('/\ALocation:\s*(.*?)\s*\z/i', $line, $match) === 1) {
                $location = $match[1];
            }
        }
        $deadline = microtime(true) + $timeoutSec;
        $received = 0;
        while (!feof($source)) {
            $chunk = fread($source, AUTO_UPDATE_COPY_CHUNK_BYTES);
            $meta = stream_get_meta_data($source);
            if ($chunk === false || !empty($meta['timed_out']) || microtime(true) > $deadline) {
                throw new AutoUpdateFailure('the request failed');
            }
            $received += strlen($chunk);
            if ($received > $maxBytes) {
                throw new AutoUpdateFailure('the answer is larger than ' . $maxBytes . ' bytes');
            }
            if (fwrite($sink, $chunk) !== strlen($chunk)) {
                throw new AutoUpdateFailure('the answer could not be written');
            }
        }
    } finally {
        fclose($source);
    }
    return array('status' => $status, 'location' => $location);
}

/**
 * One GET, following redirects itself so that every address on the way passes $isUrlAllowed before it is
 * asked. The body goes to $sinkPath, or into the answer when that is null. TLS is always verified.
 * $client picks curl or PHP streams; null takes curl where it is installed.
 */
function autoUpdateHttpGet($url, $accept, $timeoutSec, $maxBytes, $sinkPath, callable $isUrlAllowed, $maxRedirects, $client = null)
{
    if ($client === null) {
        $client = function_exists('curl_init') ? 'curl' : 'streams';
    }
    if ($client === 'streams' && !ini_get('allow_url_fopen')) {
        throw new AutoUpdateFailure('PHP has neither curl nor allow_url_fopen');
    }
    for ($redirects = 0; ; $redirects++) {
        if (!$isUrlAllowed($url)) {
            throw new AutoUpdateFailure($redirects === 0 ? 'the address is not allowed' : 'redirected to an address that is not allowed');
        }
        // @: the false it answers is handled.
        $sink = $sinkPath === null ? fopen('php://temp', 'w+b') : @fopen($sinkPath, 'wb');
        if ($sink === false) {
            throw new AutoUpdateFailure('the answer could not be written');
        }
        try {
            $answer = $client === 'curl'
                ? autoUpdateCurlRequest($url, $accept, $timeoutSec, $maxBytes, $sink)
                : autoUpdateStreamRequest($url, $accept, $timeoutSec, $maxBytes, $sink);
            $answer['body'] = null;
            if ($sinkPath === null) {
                rewind($sink);
                $answer['body'] = (string) stream_get_contents($sink);
            }
        } finally {
            fclose($sink);
        }
        if (!in_array($answer['status'], AUTO_UPDATE_REDIRECT_STATUSES, true) || $answer['location'] === null) {
            return $answer;
        }
        if ($redirects >= $maxRedirects) {
            throw new AutoUpdateFailure('too many redirects');
        }
        $url = autoUpdateRedirectTarget($url, $answer['location']);
        if ($url === null) {
            throw new AutoUpdateFailure('redirected to an address that is not allowed');
        }
    }
}

function autoUpdateTagVersion($tag)
{
    return is_string($tag) && preg_match('/\Av?(' . AUTO_UPDATE_VERSION_PATTERN . ')\z/', $tag, $match) === 1 ? $match[1] : null;
}

function autoUpdateAssetName($version)
{
    return AUTO_UPDATE_ASSET_PREFIX . $version . '.zip';
}

/**
 * The latest published release as GitHub tells it: its version and the address of its archive (null when
 * the release has none). Null when no release is published.
 */
function autoUpdateLatestRelease()
{
    $answer = autoUpdateHttpGet(autoUpdateReleaseUrl(), 'application/vnd.github+json', AUTO_UPDATE_RELEASE_TIMEOUT_SEC, AUTO_UPDATE_MAX_JSON_BYTES, null, 'isAutoUpdateSourceUrl', AUTO_UPDATE_MAX_SOURCE_REDIRECTS);
    if ($answer['status'] === 404) {
        return null;
    }
    if ($answer['status'] !== 200) {
        throw new AutoUpdateFailure('GitHub answered ' . $answer['status']);
    }
    $release = json_decode($answer['body'], true);
    if (!is_array($release) || !isset($release['tag_name']) || !is_string($release['tag_name'])) {
        throw new AutoUpdateFailure('the latest release could not be read');
    }
    if (!empty($release['draft']) || !empty($release['prerelease'])) {
        throw new AutoUpdateFailure('the latest release is a draft or a prerelease');
    }
    $version = autoUpdateTagVersion($release['tag_name']);
    if ($version === null) {
        throw new AutoUpdateFailure('the latest release is not named after a version');
    }
    $assetUrl = null;
    foreach (isset($release['assets']) && is_array($release['assets']) ? $release['assets'] : array() as $asset) {
        if (is_array($asset) && isset($asset['name'], $asset['browser_download_url']) && $asset['name'] === autoUpdateAssetName($version) && is_string($asset['browser_download_url'])) {
            $assetUrl = $asset['browser_download_url'];
            break;
        }
    }
    return array('version' => $version, 'assetUrl' => $assetUrl);
}

/**
 * Deletes a file or a folder with everything in it, never following a link out of it. True when nothing
 * is left at the path.
 */
function autoUpdateDeleteTree($path)
{
    // @ in this function: a file that is already gone or cannot be removed warns; the answers are checked.
    if (is_link($path) || is_file($path)) {
        return @unlink($path);
    }
    if (!is_dir($path)) {
        return !file_exists($path);
    }
    $names = @scandir($path);
    if ($names === false) {
        return false;
    }
    $isEmptied = true;
    foreach ($names as $name) {
        if ($name !== '.' && $name !== '..' && !autoUpdateDeleteTree($path . '/' . $name)) {
            $isEmptied = false;
        }
    }
    return $isEmptied && @rmdir($path);
}

function autoUpdateFolderNames($folder, $pattern)
{
    $names = array();
    foreach (is_dir($folder) ? scandir($folder) : array() as $name) {
        if (preg_match($pattern, $name) === 1) {
            $names[] = $name;
        }
    }
    return $names;
}

function autoUpdateResetOpcache($root)
{
    clearstatcache();
    // @: a host that restricts the OPcache API (opcache.restrict_api) warns; its cache then expires by its own rules.
    if (function_exists('opcache_invalidate')) {
        @opcache_invalidate($root . '/api.php', true);
    }
    if (function_exists('opcache_reset')) {
        @opcache_reset();
    }
}

/**
 * Puts the backed-up top-level files back, api.php first: it decides which version the site serves. False
 * when api.php could not be put back, and then nothing else was: the other files belong with the api.php
 * that is still there.
 */
function autoUpdateRestoreBackup($root, $backup)
{
    // @ in this function: a failed rename warns; its answer is checked.
    if (is_file($backup . '/api.php') && !@rename($backup . '/api.php', $root . '/api.php')) {
        return false;
    }
    $isRestored = true;
    foreach (AUTO_UPDATE_TOP_LEVEL_FILES as $file) {
        if (is_file($backup . '/' . $file) && !@rename($backup . '/' . $file, $root . '/' . $file)) {
            $isRestored = false;
        }
    }
    return $isRestored;
}

/**
 * Finishes or undoes what an update that was cut off left: a staging folder in the installed version's
 * folder means api.php was not replaced yet, so its completed backup is put back; every other version
 * folder is either the old one of an update whose api.php was in, or the new one of an update whose
 * api.php was not, and is removed with all it holds. Nothing else in the module folder is touched.
 */
function autoUpdateCleanLeftovers($root, $installed)
{
    $installedFolder = $root . '/' . $installed;
    $hasRestored = false;
    foreach (autoUpdateFolderNames($installedFolder, '/\A' . preg_quote(AUTO_UPDATE_STAGING_PREFIX, '/') . '[0-9a-f]+\z/') as $name) {
        $staging = $installedFolder . '/' . $name;
        $backup = $staging . '/backup';
        if (is_file($backup . '/' . AUTO_UPDATE_BACKUP_COMPLETE_FILE)) {
            if (!autoUpdateRestoreBackup($root, $backup)) {
                throw new AutoUpdateFailure('the files an earlier update replaced could not be put back');
            }
            $hasRestored = true;
            error_log('smartCARS: auto-update: put back the files an earlier update replaced');
        }
        if (!autoUpdateDeleteTree($staging)) {
            throw new AutoUpdateFailure('the staging folder of an earlier update could not be removed');
        }
    }
    foreach (autoUpdateFolderNames($root, '/\A[0-9]+\.[0-9]+\.[0-9]+\z/') as $name) {
        if ($name === $installed) {
            continue;
        }
        if (!autoUpdateDeleteTree($root . '/' . $name)) {
            throw new AutoUpdateFailure('the folder ' . $name . ' of another version could not be removed');
        }
        error_log('smartCARS: auto-update: removed the folder of version ' . $name);
    }
    if ($hasRestored) {
        autoUpdateResetOpcache($root);
    }
}

/**
 * The archive's entries, checked before anything is written: only the release's own top-level files and
 * one folder named after the version, no name that could leave the folder it is unpacked to, no link.
 */
function autoUpdateArchiveEntries(ZipArchive $zip, $version)
{
    if ($zip->numFiles < 1 || $zip->numFiles > AUTO_UPDATE_MAX_ENTRIES) {
        throw new AutoUpdateFailure('the archive holds no entry or too many');
    }
    $entries = array();
    $seen = array();
    $size = 0;
    for ($index = 0; $index < $zip->numFiles; $index++) {
        $stat = $zip->statIndex($index);
        $name = is_array($stat) && isset($stat['name']) && is_string($stat['name']) ? $stat['name'] : '';
        if (preg_match('/\A[A-Za-z0-9._-]+(?:\/[A-Za-z0-9._-]+)*\/?\z/', $name) !== 1) {
            throw new AutoUpdateFailure('the archive holds an entry with an unsafe name');
        }
        $isFolder = substr($name, -1) === '/';
        $segments = explode('/', rtrim($name, '/'));
        if (in_array('.', $segments, true) || in_array('..', $segments, true)) {
            throw new AutoUpdateFailure('the archive holds an entry with an unsafe name');
        }
        $system = 0;
        $attributes = 0;
        if ($zip->getExternalAttributesIndex($index, $system, $attributes) && $system === ZipArchive::OPSYS_UNIX) {
            $type = ($attributes >> 16) & AUTO_UPDATE_UNIX_FILE_TYPE_MASK;
            if ($type !== 0 && $type !== AUTO_UPDATE_UNIX_REGULAR_FILE && $type !== AUTO_UPDATE_UNIX_FOLDER) {
                throw new AutoUpdateFailure('the archive holds a link or a special file');
            }
        }
        $baseName = lowerAscii($segments[count($segments) - 1]);
        if (substr($baseName, -4) === '.pem') {
            throw new AutoUpdateFailure('the archive holds a .pem file');
        }
        if ($baseName === 'smartcars-config.php') {
            throw new AutoUpdateFailure('the archive holds a smartcars-config.php');
        }
        if (count($segments) === 1 && !$isFolder) {
            if (!in_array($name, AUTO_UPDATE_TOP_LEVEL_FILES, true)) {
                throw new AutoUpdateFailure('the archive holds a file that is not part of a release');
            }
        } else if ($segments[0] !== $version) {
            throw new AutoUpdateFailure('the archive holds a folder other than ' . $version);
        }
        // Compared without case: two names a file system takes for one would overwrite each other.
        $key = lowerAscii(rtrim($name, '/'));
        if (isset($seen[$key])) {
            throw new AutoUpdateFailure('the archive holds an entry twice');
        }
        $seen[$key] = true;
        $size += isset($stat['size']) ? intval($stat['size']) : 0;
        if ($size > AUTO_UPDATE_MAX_UNPACKED_BYTES) {
            throw new AutoUpdateFailure('the archive unpacks to more than ' . AUTO_UPDATE_MAX_UNPACKED_BYTES . ' bytes');
        }
        $entries[] = array('name' => rtrim($name, '/'), 'isFolder' => $isFolder, 'size' => isset($stat['size']) ? intval($stat['size']) : 0);
    }
    $names = array();
    foreach ($entries as $entry) {
        if (!$entry['isFolder']) {
            $names[$entry['name']] = true;
        }
    }
    foreach (array_merge(AUTO_UPDATE_TOP_LEVEL_FILES, array($version . '/handlers/' . AUTO_UPDATE_HANDLER . '/environment.php')) as $required) {
        if (!isset($names[$required])) {
            throw new AutoUpdateFailure('the archive lacks ' . $required);
        }
    }
    return $entries;
}

function autoUpdateUnpack($archivePath, $target, $version)
{
    $zip = new ZipArchive();
    if ($zip->open($archivePath) !== true) {
        throw new AutoUpdateFailure('the archive could not be opened');
    }
    try {
        $entries = autoUpdateArchiveEntries($zip, $version);
        // @ in this function: a failed step warns; its answer is checked.
        if (!@mkdir($target)) {
            throw new AutoUpdateFailure('the archive could not be unpacked');
        }
        foreach ($entries as $entry) {
            $path = $target . '/' . $entry['name'];
            $folder = $entry['isFolder'] ? $path : dirname($path);
            if (!is_dir($folder) && !@mkdir($folder, 0777, true)) {
                throw new AutoUpdateFailure('the archive could not be unpacked');
            }
            if ($entry['isFolder']) {
                continue;
            }
            $source = $zip->getStream($entry['name']);
            // x: an entry never lands on a file another entry wrote.
            $sink = $source === false ? false : @fopen($path, 'xb');
            if ($source === false || $sink === false) {
                throw new AutoUpdateFailure('the archive could not be unpacked');
            }
            $written = 0;
            while (!feof($source) && $written <= $entry['size']) {
                $chunk = fread($source, AUTO_UPDATE_COPY_CHUNK_BYTES);
                if ($chunk === false || fwrite($sink, $chunk) !== strlen($chunk)) {
                    break;
                }
                $written += strlen($chunk);
            }
            fclose($source);
            fclose($sink);
            if ($written !== $entry['size']) {
                throw new AutoUpdateFailure('the archive could not be unpacked');
            }
        }
    } finally {
        $zip->close();
    }
}

// The health check loads only api.php and a few assets, so a file that does not parse elsewhere would
// install as healthy; and a release written for a newer PHP than this host's is refused here.
function autoUpdateLint($folder)
{
    $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($folder, FilesystemIterator::SKIP_DOTS));
    foreach ($files as $file) {
        $path = $file->getPathname();
        if (preg_match('/\.php\z/i', $path) !== 1) {
            continue;
        }
        try {
            token_get_all((string) file_get_contents($path), TOKEN_PARSE);
        } catch (Error $e) {
            throw new AutoUpdateFailure('syntax error in ' . substr($path, strlen($folder) + 1) . ' line ' . $e->getLine());
        }
    }
}

function autoUpdateBackUp($root, $backup)
{
    // @ in this function: a failed step warns; its answer is checked.
    if (!@mkdir($backup)) {
        throw new AutoUpdateFailure('the backup folder could not be made');
    }
    foreach (AUTO_UPDATE_TOP_LEVEL_FILES as $file) {
        $source = $root . '/' . $file;
        if (!is_file($source)) {
            continue;
        }
        // Copied under another name first: a copy cut off half way is never taken for a backup.
        $copy = $backup . '/' . $file . '.tmp';
        if (!@copy($source, $copy) || filesize($copy) !== filesize($source) || !@rename($copy, $backup . '/' . $file)) {
            throw new AutoUpdateFailure($file . ' could not be backed up');
        }
    }
    // Written last: only a backup that holds every file is ever put back (autoUpdateCleanLeftovers).
    if (@file_put_contents($backup . '/' . AUTO_UPDATE_BACKUP_COMPLETE_FILE, '') === false) {
        throw new AutoUpdateFailure('the backup could not be completed');
    }
}

/**
 * Replaces the top-level files with the unpacked ones, each by a rename on the same file system, so a
 * request never reads half a file. api.php goes last: until then the site serves the installed version.
 */
function autoUpdateReplaceTopLevelFiles($root, $files)
{
    $order = array_merge(array_diff(AUTO_UPDATE_TOP_LEVEL_FILES, array('api.php')), array('api.php'));
    foreach ($order as $file) {
        // @: a failed step warns; the rename's answer is checked, and a mode that cannot be copied is left as unpacked.
        $mode = @fileperms($root . '/' . $file);
        if ($mode !== false) {
            @chmod($files . '/' . $file, $mode & 0777);
        }
        if (!@rename($files . '/' . $file, $root . '/' . $file)) {
            throw new AutoUpdateFailure($file . ' could not be replaced');
        }
    }
}

// The full address of GET /, http or https as the site is set up; null when it cannot be told.
function autoUpdateHealthUrl()
{
    $url = moduleScriptUrlAsWritten();
    if ($url === null || canonicalScriptUrl($url) === null) {
        return null;
    }
    $schemeLength = strpos($url, ':');
    $url = lowerAscii(substr($url, 0, $schemeLength)) . rtrim(substr($url, $schemeLength), '/') . '/';
    return autoUpdateUrlParts($url) === null ? null : $url;
}

/**
 * What GET / answers: the version it serves as the handler, or the reason it serves none.
 */
function autoUpdateHealthAnswer($healthUrl)
{
    $origin = autoUpdateUrlParts($healthUrl);
    $isSameHost = function ($url) use ($origin) {
        $parts = autoUpdateUrlParts($url);
        return $parts !== null && $parts['host'] === $origin['host'];
    };
    try {
        $answer = autoUpdateHttpGet($healthUrl, 'application/json', AUTO_UPDATE_HEALTH_TIMEOUT_SEC, AUTO_UPDATE_MAX_JSON_BYTES, null, $isSameHost, AUTO_UPDATE_MAX_HEALTH_REDIRECTS);
    } catch (AutoUpdateFailure $e) {
        return array('version' => null, 'problem' => 'the health check failed: ' . $e->getMessage());
    }
    if ($answer['status'] !== 200) {
        return array('version' => null, 'problem' => 'the health check answered ' . $answer['status']);
    }
    $body = json_decode($answer['body'], true);
    if (!is_array($body) || !isset($body['handler']) || $body['handler'] !== AUTO_UPDATE_HANDLER) {
        return array('version' => null, 'problem' => 'the health check was not answered by the ' . AUTO_UPDATE_HANDLER . ' handler');
    }
    $version = isset($body['apiVersion']) ? autoUpdateTagVersion($body['apiVersion']) : null;
    return array('version' => $version, 'problem' => $version === null ? 'the health check answered no version' : null);
}

/**
 * Null when GET / answers as the handler at the new version; else the reason it does not. An answer at
 * the old version is asked for again: without the OPcache reset (a host that restricts it), the web server
 * serves the old api.php until its cache looks at the file again, 2 s later by default. Any other failure
 * is final at once, so a release that breaks the site is not left in place while waiting.
 */
function autoUpdateHealthProblem($healthUrl, $version, $installed)
{
    for ($attempt = 1; ; $attempt++) {
        $answer = autoUpdateHealthAnswer($healthUrl);
        if ($answer['problem'] !== null) {
            return $answer['problem'];
        }
        if ($answer['version'] === $version) {
            return null;
        }
        if ($answer['version'] !== $installed || $attempt >= AUTO_UPDATE_HEALTH_ATTEMPTS) {
            return 'the health check answered version ' . $answer['version'] . ' instead of ' . $version
                . ($answer['version'] === $installed ? ' (the web server may be serving cached PHP code)' : '');
        }
        sleep(AUTO_UPDATE_HEALTH_RETRY_SEC);
    }
}

function autoUpdateInstall(Database &$database, $root, $installed, array $release)
{
    $version = $release['version'];
    if ($release['assetUrl'] === null) {
        throw new AutoUpdateFailure('release ' . $version . ' has no ' . autoUpdateAssetName($version));
    }
    $healthUrl = autoUpdateHealthUrl();
    if ($healthUrl === null) {
        throw new AutoUpdateFailure('the script URL of this site is not known, so the update could not be checked (set scriptUrl in smartcars-config.php)');
    }
    $newFolder = $root . '/' . $version;
    // Inside the installed version's folder: web requests are refused there, and it is on the module's file system.
    $staging = $root . '/' . $installed . '/' . AUTO_UPDATE_STAGING_PREFIX . bin2hex(random_bytes(8));
    $files = $staging . '/files';
    $backup = $staging . '/backup';
    if (file_exists($newFolder)) {
        throw new AutoUpdateFailure('a folder named ' . $version . ' is in the way');
    }
    // @ here and below: a failed step warns; its answer is checked.
    if (!@mkdir($staging)) {
        throw new AutoUpdateFailure('the staging folder could not be made');
    }
    $isNewFolderInPlace = false;
    try {
        $archive = $staging . '/release.zip';
        $answer = autoUpdateHttpGet($release['assetUrl'], 'application/octet-stream', AUTO_UPDATE_DOWNLOAD_TIMEOUT_SEC, AUTO_UPDATE_MAX_ARCHIVE_BYTES, $archive, 'isAutoUpdateSourceUrl', AUTO_UPDATE_MAX_SOURCE_REDIRECTS);
        if ($answer['status'] !== 200) {
            throw new AutoUpdateFailure('the download answered ' . $answer['status']);
        }
        autoUpdateUnpack($archive, $files, $version);
        autoUpdateLint($files);
        // The installed version is read from this line, so an api.php serving another one would never match its release.
        if (apiFileVersion($files . '/api.php') !== $version) {
            throw new AutoUpdateFailure('the archive\'s api.php does not serve ' . $version);
        }
        if (!@rename($files . '/' . $version, $newFolder)) {
            throw new AutoUpdateFailure('the folder ' . $version . ' could not be moved into place');
        }
        $isNewFolderInPlace = true;
        autoUpdateBackUp($root, $backup);
    } catch (Throwable $e) {
        if ($isNewFolderInPlace) {
            autoUpdateDeleteTree($newFolder);
        }
        autoUpdateDeleteTree($staging);
        throw $e;
    }

    try {
        autoUpdateReplaceTopLevelFiles($root, $files);
        autoUpdateResetOpcache($root);
        $problem = autoUpdateHealthProblem($healthUrl, $version, $installed);
    } catch (AutoUpdateFailure $e) {
        $problem = $e->getMessage();
    } catch (Throwable $e) {
        $problem = 'unexpected error (' . get_class($e) . ')';
    }

    if ($problem !== null) {
        $isRestored = autoUpdateRestoreBackup($root, $backup);
        clearstatcache();
        $isOldVersionServed = installedModuleVersion() === $installed;
        $isCleaned = false;
        // Only once the old api.php is back: until then the new folder is the one the site serves. The
        // backup stays while a file is still to be put back from it: the next update check does that.
        if ($isOldVersionServed) {
            $isCleaned = autoUpdateDeleteTree($newFolder);
            if ($isRestored) {
                $isCleaned = autoUpdateDeleteTree($staging) && $isCleaned;
            }
        }
        autoUpdateResetOpcache($root);
        if (!$isOldVersionServed) {
            $result = 'ROLLBACK FAILED, version ' . $version . ' is still served, copy the module\'s files again by hand: ' . $problem;
        } else if (!$isRestored || !$isCleaned) {
            $result = 'rolled back: ' . $problem . '; some files were left, the next update check puts them right';
        } else {
            $result = 'rolled back: ' . $problem;
        }
        autoUpdateFinish($database, $version, $result, array(
            'rolledBackVersion' => $version,
            'rolledBackReason' => autoUpdateText($problem, AUTO_UPDATE_TEXT_MAX_LENGTH),
        ));
        return;
    }

    // The old folder holds the staging and the backup, and the code that runs here: nothing is loaded from it after this.
    $isOldFolderRemoved = autoUpdateDeleteTree($root . '/' . $installed);
    autoUpdateFinish(
        $database,
        $version,
        $isOldFolderRemoved ? 'installed' : 'installed; the folder ' . $installed . ' could not be removed, the next update check tries again',
        array('rolledBackVersion' => null, 'rolledBackReason' => null)
    );
}

/**
 * Installs the latest published release when it is newer than the installed version. The nudge only starts
 * it: $tagHint never names what is installed, it only tells when GitHub's answer may be a stale one.
 */
function runAutoUpdate(Database $database, $tagHint)
{
    error_log('smartCARS: auto-update started');
    $version = null;
    try {
        $root = moduleRootFolder();
        $installed = installedModuleVersion();
        $running = basename(dirname(__DIR__, 3));
        if ($installed === null) {
            throw new AutoUpdateFailure('the installed version could not be read from api.php');
        }
        // A leftover version folder still answers ?v=: its code must not clean up or switch the installed one.
        if ($running !== $installed) {
            throw new AutoUpdateFailure('version ' . $running . ' was asked to update while ' . $installed . ' is installed');
        }
        autoUpdateCleanLeftovers($root, $installed);

        $release = autoUpdateLatestRelease();
        // GitHub can answer from a cache for a while after a release: a nudge that names another release
        // than the installed one GitHub still reports is asked about once more before it is skipped.
        if ($release !== null && $release['version'] === $installed && $tagHint !== null && autoUpdateTagVersion($tagHint) !== $installed) {
            sleep(AUTO_UPDATE_STALE_RETRY_SEC);
            $release = autoUpdateLatestRelease();
        }
        if ($release === null) {
            autoUpdateFinish($database, null, 'skipped: no release published');
            return;
        }
        $version = $release['version'];
        if ($version === $installed) {
            autoUpdateFinish($database, $version, 'skipped: already installed');
            return;
        }
        if (version_compare($version, $installed, '<')) {
            autoUpdateFinish($database, $version, 'skipped: release ' . $version . ' is older than the installed ' . $installed);
            return;
        }
        $state = autoUpdateRolledBackRelease($database);
        if ($state['rolledBackVersion'] === $version) {
            autoUpdateFinish($database, $version, 'skipped: this release was rolled back before' . ($state['rolledBackReason'] === null ? '' : ' (' . $state['rolledBackReason'] . ')'));
            return;
        }
        autoUpdateInstall($database, $root, $installed, $release);
    } catch (AutoUpdateFailure $e) {
        autoUpdateFinish($database, $version, 'failed: ' . $e->getMessage());
    } catch (Throwable $e) {
        autoUpdateFinish($database, $version, 'failed: unexpected error (' . get_class($e) . ')');
    }
}
