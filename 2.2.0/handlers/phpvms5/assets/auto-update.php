<?php
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/analyses.php';
require_once __DIR__ . '/locks.php';
require_once __DIR__ . '/signed-requests.php';
require_once __DIR__ . '/auto-update-source.php';

define('AUTO_UPDATE_TABLE', 'smartCARS3_AutoUpdate');
define('AUTO_UPDATE_ROW_ID', 1);
define('AUTO_UPDATE_LOCK', 'auto_update');
define('AUTO_UPDATE_TIME_LIMIT_SEC', 600);
define('AUTO_UPDATE_VERSION_MAX_LENGTH', 16);
define('AUTO_UPDATE_TEXT_MAX_LENGTH', 255);
define('AUTO_UPDATE_UNSUPPORTED_OPENSSL', 'openssl');
define('AUTO_UPDATE_UNSUPPORTED_ZIP', 'zip');
define('AUTO_UPDATE_UNSUPPORTED_NOT_WRITABLE', 'not_writable');
define('AUTO_UPDATE_UNSUPPORTED_NO_HTTP', 'no_http');
define('AUTO_UPDATE_INTERRUPTED_REASON', 'interrupted before the health check ended');
define('AUTO_UPDATE_ROLLBACK_FAILED_PREFIX', 'ROLLBACK FAILED: ');
define('AUTO_UPDATE_MODE_MASK', 0777);
// The setgid bit kept: on a host that sets it, files made in the folder later keep the folder's group.
define('AUTO_UPDATE_FOLDER_MODE_MASK', 02777);
define('NUDGE_MAX_CLOCK_SKEW_SEC', 300);
define('NUDGE_COOLDOWN_SEC', 3600);
define('NUDGE_MAX_TAG_LENGTH', 100);
define('NUDGE_TEST_KEY_FILE', 'smartcars-nudge-test-key.pem');
const AUTO_UPDATE_TOP_LEVEL_FILES = array('api.php', '.htaccess', 'LICENSE', 'README.md', 'smartcars-config.sample.php');
define('AUTO_UPDATE_HANDLER', 'phpvms5');
define('AUTO_UPDATE_MAX_ARCHIVE_BYTES', 10485760);
define('AUTO_UPDATE_MAX_UNPACKED_BYTES', 52428800);
define('AUTO_UPDATE_MAX_ENTRIES', 2000);
define('AUTO_UPDATE_MAX_HEALTH_REDIRECTS', 3);
define('AUTO_UPDATE_DOWNLOAD_TIMEOUT_SEC', 60);
define('AUTO_UPDATE_HEALTH_TIMEOUT_SEC', 10);
define('AUTO_UPDATE_HEALTH_ATTEMPTS', 3);
define('AUTO_UPDATE_HEALTH_RETRY_SEC', 3);
// api.php answers GET / with the installed version for it, never with the one an interrupted update replaced.
define('AUTO_UPDATE_HEALTH_CHECK_HEADER', 'X-SmartCARS-Health-Check: 1');
define('AUTO_UPDATE_STALE_RETRY_SEC', 5);
define('AUTO_UPDATE_STAGING_PREFIX', '.update-');
define('AUTO_UPDATE_STAGING_PATTERN', '/\A' . preg_quote(AUTO_UPDATE_STAGING_PREFIX, '/') . '[0-9a-f]+\z/');
define('AUTO_UPDATE_VERSION_FOLDER_PATTERN', '/\A[0-9]+\.[0-9]+\.[0-9]+\z/');
define('AUTO_UPDATE_BACKUP_COMPLETE_FILE', 'complete');
define('AUTO_UPDATE_UNIX_FILE_TYPE_MASK', 0170000);
define('AUTO_UPDATE_UNIX_REGULAR_FILE', 0100000);
define('AUTO_UPDATE_UNIX_FOLDER', 0040000);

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
    if (autoUpdateHttpClient() === null) {
        return AUTO_UPDATE_UNSUPPORTED_NO_HTTP;
    }
    $root = moduleRootFolder();
    $version = installedModuleVersion();
    $paths = array($root);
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
    if (autoUpdateHasUnwritableFolder($root . '/' . ($version === null ? basename(dirname(__DIR__, 3)) : $version))) {
        return AUTO_UPDATE_UNSUPPORTED_NOT_WRITABLE;
    }
    return null;
}

// An update ends by deleting the old version folder with all it holds: one folder in it the web server
// cannot write would keep its files, and the old version reachable, for good.
function autoUpdateHasUnwritableFolder($folder)
{
    if (!is_dir($folder) || !is_writable($folder)) {
        return true;
    }
    // @: a folder that cannot be listed warns; its contents could not be deleted either.
    $names = @scandir($folder);
    if ($names === false) {
        return true;
    }
    foreach ($names as $name) {
        $path = $folder . '/' . $name;
        if ($name !== '.' && $name !== '..' && is_dir($path) && !is_link($path) && autoUpdateHasUnwritableFolder($path)) {
            return true;
        }
    }
    return false;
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
    autoUpdateSaveState($database, array_merge($values, $otherValues), false);
}

function releaseAutoUpdateLock(Database $database)
{
    $database->fetch('SELECT RELEASE_LOCK(?)', array(moduleLockName(AUTO_UPDATE_LOCK)));
}

/**
 * True when this nudge may start an update: no other update runs and the last nudge whose signature passed
 * is an hour old. The lock belongs to this connection: it is held until releaseAutoUpdateLock or the end of
 * the request, unless the server closes the connection first, and then autoUpdateOnLiveConnection takes it
 * again on the new one. The hour this nudge starts refuses any other nudge in between.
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
 * Runs the work on the request's connection, or on a new one when that one no longer answers: a host can
 * close a connection left idle during the download (wait_timeout), and the result must still be written.
 * The update lock went with the closed connection, so it is taken again on the new one; when another
 * request holds it by then, the update stops here, unless $isLockRequired is false (its result).
 */
function autoUpdateOnLiveConnection(Database &$database, callable $work, $isLockRequired = true)
{
    try {
        // @: a closed connection warns as well as throws; it is replaced below.
        $isAlive = @$database->fetch('SELECT 1') !== null;
    } catch (Throwable $e) {
        $isAlive = false;
    }
    if (!$isAlive) {
        $database = new Database(dbName, dbHost, dbUsername, dbPassword);
        $lock = autoUpdateFetch($database, 'SELECT GET_LOCK(?, 0) AS isObtained', array(moduleLockName(AUTO_UPDATE_LOCK)));
        $isObtained = intval($lock[0]['isObtained']) === 1;
        if (!$isObtained && $isLockRequired) {
            throw new AutoUpdateFailure('the update lock was lost');
        }
        if ($isObtained) {
            error_log('smartCARS: auto-update: the database connection was lost, the update lock was taken again on a new one');
        }
    }
    return $work($database);
}

function autoUpdateSaveState(Database &$database, array $values, $isLockRequired = true)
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
    }, $isLockRequired);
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
 * Puts the backed-up top-level files back, api.php first: it decides which version the site serves, and
 * removes the files the site did not have before (the backup's marker names them). False when api.php
 * could not be put back, and then nothing else was: the other files belong with the api.php that is still
 * there.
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
    $marker = $backup . '/' . AUTO_UPDATE_BACKUP_COMPLETE_FILE;
    $absent = is_file($marker) ? explode("\n", (string) file_get_contents($marker)) : array();
    foreach (AUTO_UPDATE_TOP_LEVEL_FILES as $file) {
        if ($file !== 'api.php' && in_array($file, $absent, true) && is_file($root . '/' . $file) && !@unlink($root . '/' . $file)) {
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
    foreach (autoUpdateFolderNames($installedFolder, AUTO_UPDATE_STAGING_PATTERN) as $name) {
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
    foreach (autoUpdateFolderNames($root, AUTO_UPDATE_VERSION_FOLDER_PATTERN) as $name) {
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
    $absent = array();
    foreach (AUTO_UPDATE_TOP_LEVEL_FILES as $file) {
        $source = $root . '/' . $file;
        if (!is_file($source)) {
            $absent[] = $file;
            continue;
        }
        // Copied under another name first: a copy cut off half way is never taken for a backup.
        $copy = $backup . '/' . $file . '.tmp';
        if (!@copy($source, $copy) || filesize($copy) !== filesize($source)) {
            throw new AutoUpdateFailure($file . ' could not be backed up');
        }
        $mode = @fileperms($source);
        if ($mode !== false) {
            @chmod($copy, $mode & AUTO_UPDATE_MODE_MASK);
        }
        if (!@rename($copy, $backup . '/' . $file)) {
            throw new AutoUpdateFailure($file . ' could not be backed up');
        }
    }
    // Written last: only a backup that holds every file is ever put back (autoUpdateCleanLeftovers). It
    // names the files the site did not have, which a rollback removes again.
    if (@file_put_contents($backup . '/' . AUTO_UPDATE_BACKUP_COMPLETE_FILE, implode("\n", $absent)) === false) {
        throw new AutoUpdateFailure('the backup could not be completed');
    }
}

// A host's files can need a mode of its own to be served or managed (group-writable, say): what is
// unpacked takes the modes of the installed version's folder and of one of its files.
function autoUpdateApplyModes($path, $folderMode, $fileMode)
{
    $mode = is_dir($path) ? $folderMode : $fileMode;
    if ($mode !== false) {
        // @: a mode that cannot be set warns; the entry then keeps the mode it was unpacked with.
        @chmod($path, $mode & (is_dir($path) ? AUTO_UPDATE_FOLDER_MODE_MASK : AUTO_UPDATE_MODE_MASK));
    }
    foreach (is_dir($path) ? scandir($path) : array() as $name) {
        if ($name !== '.' && $name !== '..') {
            autoUpdateApplyModes($path . '/' . $name, $folderMode, $fileMode);
        }
    }
}

/**
 * Replaces the top-level files with the unpacked ones, each by a rename on the same file system, so a
 * request never reads half a file. api.php goes last: until then the site serves the installed version.
 */
function autoUpdateReplaceTopLevelFiles($root, $files, $newFileMode)
{
    $order = array_merge(array_diff(AUTO_UPDATE_TOP_LEVEL_FILES, array('api.php')), array('api.php'));
    foreach ($order as $file) {
        // @: a failed step warns; the rename's answer is checked, and a mode that cannot be copied is left as unpacked.
        $mode = is_file($root . '/' . $file) ? @fileperms($root . '/' . $file) : $newFileMode;
        if ($mode !== false) {
            @chmod($files . '/' . $file, $mode & AUTO_UPDATE_MODE_MASK);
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

// The same host, and never from https down to http, at any hop: the check would no longer reach the site over
// verified TLS.
function isAutoUpdateHealthRedirectAllowed($healthUrl, $previousUrl, $url)
{
    $origin = autoUpdateUrlParts($healthUrl);
    $previous = autoUpdateUrlParts($previousUrl);
    $parts = autoUpdateUrlParts($url);
    if ($origin === null || $previous === null || $parts === null || $parts['host'] !== $origin['host']) {
        return false;
    }
    if ($previous['scheme'] === 'https' && $parts['scheme'] !== 'https') {
        return false;
    }
    if ($parts['scheme'] === $origin['scheme']) {
        return $parts['port'] === $origin['port'];
    }
    return $parts['scheme'] === 'https' && $parts['port'] === 443;
}

// The address check for one health check's hops, in order: each call is the next hop, the first the URL itself.
function autoUpdateHealthRedirectRule($healthUrl)
{
    $previousUrl = $healthUrl;
    return function ($url) use ($healthUrl, &$previousUrl) {
        if (!isAutoUpdateHealthRedirectAllowed($healthUrl, $previousUrl, $url)) {
            return false;
        }
        $previousUrl = $url;
        return true;
    };
}

function autoUpdateHealthAnswer($healthUrl)
{
    try {
        $answer = autoUpdateHttpGet($healthUrl, 'application/json', AUTO_UPDATE_HEALTH_TIMEOUT_SEC, AUTO_UPDATE_MAX_JSON_BYTES, null, autoUpdateHealthRedirectRule($healthUrl), AUTO_UPDATE_MAX_HEALTH_REDIRECTS, null, array(AUTO_UPDATE_HEALTH_CHECK_HEADER));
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
    if (autoUpdateHasUnwritableFolder($root . '/' . $installed)) {
        throw new AutoUpdateFailure('a folder inside ' . $installed . '/ is not writable by the web server, so that version could not be removed after the update');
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
        $answer = autoUpdateHttpGet($release['assetUrl'], 'application/octet-stream', AUTO_UPDATE_DOWNLOAD_TIMEOUT_SEC, AUTO_UPDATE_MAX_ARCHIVE_BYTES, $archive, 'isAutoUpdateAssetUrl', AUTO_UPDATE_MAX_SOURCE_REDIRECTS);
        if ($answer['status'] !== 200) {
            throw new AutoUpdateFailure('the download answered ' . $answer['status']);
        }
        autoUpdateUnpack($archive, $files, $version);
        autoUpdateLint($files);
        // The installed version is read from this line, so an api.php serving another one would never match its release.
        if (apiFileVersion($files . '/api.php') !== $version) {
            throw new AutoUpdateFailure('the archive\'s api.php does not serve ' . $version);
        }
        // @: an unreadable mode warns; the unpacked modes are then kept.
        $folderMode = @fileperms($root . '/' . $installed);
        $fileMode = @fileperms($root . '/' . $installed . '/handlers/' . AUTO_UPDATE_HANDLER . '/environment.php');
        autoUpdateApplyModes($files . '/' . $version, $folderMode, $fileMode);
        if (!@rename($files . '/' . $version, $newFolder)) {
            throw new AutoUpdateFailure('the folder ' . $version . ' could not be moved into place');
        }
        $isNewFolderInPlace = true;
        autoUpdateBackUp($root, $backup);
        // Before the first live file changes: an update cut off from here on leaves its release remembered,
        // whatever happens to this request and its connection.
        try {
            autoUpdateSaveState($database, array('rolledBackVersion' => $version, 'rolledBackReason' => AUTO_UPDATE_INTERRUPTED_REASON));
        } catch (AutoUpdateFailure $e) {
            throw $e;
        } catch (Throwable $e) {
            throw new AutoUpdateFailure('the update state could not be written');
        }
    } catch (Throwable $e) {
        if ($isNewFolderInPlace) {
            autoUpdateDeleteTree($newFolder);
        }
        autoUpdateDeleteTree($staging);
        throw $e;
    }

    try {
        autoUpdateReplaceTopLevelFiles($root, $files, $fileMode);
        autoUpdateResetOpcache($root);
        $problem = autoUpdateHealthProblem($healthUrl, $version, $installed);
    } catch (AutoUpdateFailure $e) {
        $problem = $e->getMessage();
    } catch (Throwable $e) {
        $problem = 'unexpected error (' . get_class($e) . ')';
    }

    if ($problem !== null) {
        autoUpdateRollBack($database, $root, $version, $installed, $staging, $problem);
        return;
    }

    // The old folder holds the staging and the backup, and the code that runs here: nothing is loaded from it after this.
    $isOldFolderRemoved = autoUpdateRemoveReplacedFolder($database, $root, $installed, $staging);
    autoUpdateFinish(
        $database,
        $version,
        $isOldFolderRemoved ? 'installed' : 'installed; the folder ' . $installed . ' could not be removed, the next update check tries again',
        array('rolledBackVersion' => null, 'rolledBackReason' => null)
    );
}

/**
 * Puts $previous back from the backup in $staging and removes $version's folder. A rollback that could not
 * put the old api.php back is remembered with AUTO_UPDATE_ROLLBACK_FAILED_PREFIX, so no later nudge removes
 * that backup or forgets the failure.
 */
function autoUpdateRollBack(Database &$database, $root, $version, $previous, $staging, $problem)
{
    $isRestored = autoUpdateRestoreBackup($root, $staging . '/backup');
    clearstatcache();
    $isOldVersionServed = apiFileVersion($root . '/api.php') === $previous;
    $isCleaned = false;
    // Only once the old api.php is back: until then the new folder is the one the site serves. The
    // backup stays while a file is still to be put back from it: the next update check does that.
    if ($isOldVersionServed) {
        $isCleaned = autoUpdateDeleteTree($root . '/' . $version);
        if ($isRestored) {
            $isCleaned = autoUpdateDeleteTree($staging) && $isCleaned;
        }
    }
    autoUpdateResetOpcache($root);
    $reason = $problem;
    if (!$isOldVersionServed) {
        $result = 'ROLLBACK FAILED, version ' . $version . ' is still served, copy the module\'s files again by hand: ' . $problem;
        $reason = AUTO_UPDATE_ROLLBACK_FAILED_PREFIX . $problem;
    } else if (!$isRestored || !$isCleaned) {
        $result = 'rolled back: ' . $problem . '; some files were left, the next update check puts them right';
    } else {
        $result = 'rolled back: ' . $problem;
    }
    autoUpdateFinish($database, $version, $result, array(
        'rolledBackVersion' => $version,
        'rolledBackReason' => autoUpdateText($reason, AUTO_UPDATE_TEXT_MAX_LENGTH),
    ));
}

/**
 * The completed backup an update cut off after its api.php was in left in the old version's folder, as
 * array('version' => <that version>, 'staging' => <its staging folder>); null when there is none.
 */
function autoUpdatePreviousBackup($root, $installed)
{
    foreach (autoUpdateFolderNames($root, AUTO_UPDATE_VERSION_FOLDER_PATTERN) as $name) {
        $backup = $name === $installed ? null : autoUpdateBackupIn($root, $name);
        if ($backup === null) {
            continue;
        }
        if (!autoUpdateIsVersionFolderServable($root, $name)) {
            error_log('smartCARS: auto-update: the backup in the folder ' . $name . ' is not used, that version cannot run');
            continue;
        }
        return $backup;
    }
    return null;
}

// api.php's isVersionFolderServable, which this file cannot call: it also loads without api.php.
function autoUpdateIsVersionFolderServable($root, $version)
{
    $folder = $root . '/' . $version . '/handlers/' . AUTO_UPDATE_HANDLER;
    return file_exists($folder . '/environment.php') && file_exists($folder . '/assets/module.php') && file_exists($folder . '/assets/capabilities.php');
}

function autoUpdateBackupIn($root, $version)
{
    foreach (autoUpdateFolderNames($root . '/' . $version, AUTO_UPDATE_STAGING_PATTERN) as $stagingName) {
        $staging = $root . '/' . $version . '/' . $stagingName;
        if (is_file($staging . '/backup/' . AUTO_UPDATE_BACKUP_COMPLETE_FILE) && apiFileVersion($staging . '/backup/api.php') === $version) {
            return array('version' => $version, 'staging' => $staging);
        }
    }
    return null;
}

/**
 * The health check an update cut off after its api.php was in never finished, run now: true when the
 * installed version failed it and was rolled back to $previous, the backup the old version's folder still holds.
 */
function autoUpdateRecoverInterrupted(Database &$database, $root, $installed, array $previous)
{
    $healthUrl = autoUpdateHealthUrl();
    // Never rolled back unchecked: it is kept, with its backup and its marker, until it can be checked.
    if ($healthUrl === null) {
        throw new AutoUpdateFailure('the script URL of this site is not known, so the interrupted update could not be checked (set scriptUrl in smartcars-config.php)');
    }
    $problem = autoUpdateHealthProblem($healthUrl, $installed, $previous['version']);
    if ($problem === null) {
        return false;
    }
    // The connection may have closed during the health check: no file changes unless the lock is still this request's.
    autoUpdateOnLiveConnection($database, function () {
    });
    autoUpdateRollBack($database, $root, $installed, $previous['version'], $previous['staging'], $problem);
    return true;
}

/**
 * Removes the folder of $previous, the version an update replaced, with the backup in $staging. The backup's
 * marker goes first: a removal cut off part way would otherwise leave a marked backup that api.php routes to
 * and a rollback restores from, with some of its files gone.
 */
function autoUpdateRemoveReplacedFolder(Database &$database, $root, $previous, $staging)
{
    // The connection may have closed during the health check: no file changes unless the lock is still this request's.
    autoUpdateOnLiveConnection($database, function () {
    });
    $marker = $staging . '/backup/' . AUTO_UPDATE_BACKUP_COMPLETE_FILE;
    // @: a marker that cannot be removed warns; its answer is checked.
    if (is_file($marker) && !@unlink($marker)) {
        throw new AutoUpdateFailure('the backup in the folder ' . $previous . ' could not be retired');
    }
    return autoUpdateDeleteTree($root . '/' . $previous);
}

/**
 * Run by the version an update cut off after its api.php was in replaced, whose folder holds the backup:
 * the update's health check, then the rollback, or its end as the update would have ended it. The marker
 * of the backup goes first, so that api.php stops sending requests here before any of this code is removed.
 */
function autoUpdateFinishInterrupted(Database &$database, $root, $installed, array $previous, $isRemembered)
{
    if (autoUpdateRecoverInterrupted($database, $root, $installed, $previous)) {
        return;
    }
    $isOldFolderRemoved = autoUpdateRemoveReplacedFolder($database, $root, $previous['version'], $previous['staging']);
    autoUpdateFinish(
        $database,
        $installed,
        $isOldFolderRemoved ? 'installed' : 'installed; the folder ' . $previous['version'] . ' could not be removed, the next update check tries again',
        $isRemembered ? array('rolledBackVersion' => null, 'rolledBackReason' => null) : array()
    );
}

/**
 * Installs the latest published release when it is newer than the installed version. The nudge only starts
 * it: $tagHint never names what is installed, it only tells when GitHub's answer may be a stale one.
 */
function runAutoUpdate(Database &$database, $tagHint)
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
        // A leftover version folder still answers ?v=: its code must not clean up or switch the installed one,
        // unless it holds the backup of an update to the installed one that was cut off (api.php sends it the nudge).
        $previous = $running === $installed ? null : autoUpdateBackupIn($root, $running);
        if ($running !== $installed && $previous === null) {
            throw new AutoUpdateFailure('version ' . $running . ' was asked to update while ' . $installed . ' is installed');
        }
        // An update cut off after its api.php was in left its release, now the installed one, remembered.
        $state = autoUpdateRolledBackRelease($database);
        $isRemembered = $state['rolledBackVersion'] === $installed;
        if ($isRemembered && strpos((string) $state['rolledBackReason'], AUTO_UPDATE_ROLLBACK_FAILED_PREFIX) === 0) {
            $version = $installed;
            throw new AutoUpdateFailure('the rollback of this release failed earlier, copy the module\'s files again by hand');
        }
        if ($previous !== null) {
            $version = $installed;
            autoUpdateFinishInterrupted($database, $root, $installed, $previous, $isRemembered);
            return;
        }
        $interruptedBackup = $isRemembered && $state['rolledBackReason'] === AUTO_UPDATE_INTERRUPTED_REASON ? autoUpdatePreviousBackup($root, $installed) : null;
        if ($interruptedBackup !== null) {
            $version = $installed;
            if (autoUpdateRecoverInterrupted($database, $root, $installed, $interruptedBackup)) {
                return;
            }
            $version = null;
        }
        autoUpdateCleanLeftovers($root, $installed);
        if ($isRemembered) {
            autoUpdateSaveState($database, array('rolledBackVersion' => null, 'rolledBackReason' => null));
        }

        $release = autoUpdateLatestRelease();
        // GitHub can answer from a cache for a while after a release: a nudge that names another release
        // than the installed one GitHub still reports is asked about once more before it is skipped.
        if ($release !== null && version_compare($release['version'], $installed, '==') && $tagHint !== null && autoUpdateTagVersion($tagHint) !== $release['version']) {
            sleep(AUTO_UPDATE_STALE_RETRY_SEC);
            $release = autoUpdateLatestRelease();
        }
        if ($release === null) {
            autoUpdateFinish($database, null, 'skipped: no release published');
            return;
        }
        $version = $release['version'];
        if (version_compare($version, $installed, '==')) {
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
