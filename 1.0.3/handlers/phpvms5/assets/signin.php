<?php
define('SIGN_IN_FAILURE_LIMIT', 10);
define('SIGN_IN_WINDOW_SECONDS', 60);

function isSignInLimited(Database $database, $pilotId)
{
    $attempts = $database->fetch(
        'SELECT failures FROM smartCARS3_LoginAttempts WHERE pilotID = ? AND windowStart > ?',
        array(intval($pilotId), time() - SIGN_IN_WINDOW_SECONDS)
    );
    if ($attempts === null)
        error(500, 'The sign-in attempts could not be read');
    return $attempts !== array() && intval($attempts[0]['failures']) >= SIGN_IN_FAILURE_LIMIT;
}

function recordFailedSignIn(Database $database, $pilotId)
{
    $now = time();
    $windowEnd = $now - SIGN_IN_WINDOW_SECONDS;
    // MySQL applies the assignments in order, so failures must be set while windowStart still holds the old window.
    $result = $database->execute(
        'INSERT INTO smartCARS3_LoginAttempts (pilotID, windowStart, failures) VALUES (?, ?, 1)'
            . ' ON DUPLICATE KEY UPDATE failures = IF(windowStart > ?, failures + 1, 1), windowStart = IF(windowStart > ?, windowStart, ?)',
        array(intval($pilotId), $now, $windowEnd, $windowEnd, $now)
    );
    if ($result !== true)
        error(500, 'The sign-in attempt could not be recorded');
}

function clearFailedSignIns(Database $database, $pilotId)
{
    $result = $database->execute('DELETE FROM smartCARS3_LoginAttempts WHERE pilotID = ?', array(intval($pilotId)));
    if ($result !== true)
        error(500, 'The sign-in attempts could not be cleared');
}
