<?php
require_once __DIR__ . '/assets/auto-update.php';

if (!autoUpdateEnabled()) {
    echo json_encode(array('message' => 'Auto-update is disabled'));
    exit;
}

$unsupportedReason = autoUpdateUnsupportedReason();
// Without OpenSSL no nudge can be verified, so nothing is written for it.
if ($unsupportedReason === AUTO_UPDATE_UNSUPPORTED_OPENSSL) {
    echo json_encode(array('message' => 'Auto-update is not supported on this server (' . $unsupportedReason . ')'));
    exit;
}
$nudgeTimestamp = isset($_SERVER['HTTP_X_SMARTCARS_TIMESTAMP']) ? (string) $_SERVER['HTTP_X_SMARTCARS_TIMESTAMP'] : '';
$nudgeSignature = isset($_SERVER['HTTP_X_SMARTCARS_SIGNATURE']) ? (string) $_SERVER['HTTP_X_SMARTCARS_SIGNATURE'] : '';
if (!isNudgeTimestampFresh($nudgeTimestamp, time())) {
    error(401, 'Invalid or stale timestamp');
}
if (!nudgeSignatureVerifies($nudgeTimestamp, $signedRawBody, $nudgeSignature)) {
    error(401, 'Invalid signature');
}

try {
    if ($unsupportedReason !== null) {
        recordAutoUpdateResult($database, null, 'unsupported (' . $unsupportedReason . ')');
        echo json_encode(array('message' => 'Auto-update is not supported on this server (' . $unsupportedReason . ')'));
        exit;
    }
    $isClaimed = claimNudge($database);
} catch (Throwable $e) {
    // The class only: a message could quote the statement's values.
    error_log('smartCARS: the auto-update nudge failed: ' . get_class($e));
    error(500, 'The auto-update state could not be read or written');
}
if (!$isClaimed) {
    error(429, 'Auto-update was requested less than an hour ago or is running');
}

answerNudgeAndDetach();
try {
    runAutoUpdate($database, nudgeTagHint($signedRawBody));
} catch (Throwable $e) {
    error_log('smartCARS: the auto-update failed: ' . get_class($e));
}
try {
    releaseAutoUpdateLock($database);
} catch (Throwable $e) {
    // The server closed the connection during the update, which released the lock with it.
}
exit;
