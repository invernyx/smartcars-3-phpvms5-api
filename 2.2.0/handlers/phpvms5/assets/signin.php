<?php
define('SIGN_IN_FAILURE_LIMIT', 10);
define('SIGN_IN_WINDOW_SECONDS', 60);

/**
 * Counts the attempt before the password is compared, and answers whether it is within the limit. The count
 * is set and read in one statement (LAST_INSERT_ID is the connection's own), so requests sent together each
 * get their own number and a burst cannot pass the limit. The stored count stops at the limit, so refused
 * attempts do not add to it; a correct password clears it.
 */
function isSignInAttemptAllowed(Database $database, $pilotId)
{
    $now = time();
    $windowEnd = $now - SIGN_IN_WINDOW_SECONDS;
    // MySQL applies the assignments in order, so failures must be set while windowStart still holds the old window.
    $result = $database->execute(
        'INSERT INTO smartCARS3_LoginAttempts (pilotID, windowStart, failures) VALUES (?, ?, LAST_INSERT_ID(1))'
            . ' ON DUPLICATE KEY UPDATE failures = LEAST(LAST_INSERT_ID(IF(windowStart > ?, failures + 1, 1)), ' . (int) SIGN_IN_FAILURE_LIMIT . '), windowStart = IF(windowStart > ?, windowStart, ?)',
        array(intval($pilotId), $now, $windowEnd, $windowEnd, $now)
    );
    if ($result !== true)
        error(500, 'The sign-in attempt could not be recorded');
    $attempt = $database->fetch('SELECT LAST_INSERT_ID() AS attempt');
    if ($attempt === null || $attempt === array())
        error(500, 'The sign-in attempt could not be recorded');
    return intval($attempt[0]['attempt']) <= SIGN_IN_FAILURE_LIMIT;
}

function clearFailedSignIns(Database $database, $pilotId)
{
    $result = $database->execute('DELETE FROM smartCARS3_LoginAttempts WHERE pilotID = ?', array(intval($pilotId)));
    if ($result !== true)
        error(500, 'The sign-in attempts could not be cleared');
}
