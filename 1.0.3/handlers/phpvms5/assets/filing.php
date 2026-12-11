<?php

define('FILED_FLIGHT_RETENTION_SECONDS', 7 * 24 * 3600);
define('BID_LOCK_TIMEOUT_SECONDS', 10);

function withBidLock(Database $database, $bidId, callable $work)
{
    $lockName = 'smartcars_bid_' . intval($bidId);
    $lock = $database->fetch('SELECT GET_LOCK(?, ?) AS isObtained', array($lockName, BID_LOCK_TIMEOUT_SECONDS));
    if ($lock === null)
        error(500, 'The flight could not be locked');
    if (intval($lock[0]['isObtained']) !== 1)
        refuse(409, 'This flight is being filed, try again in a moment', 'flight_busy');

    // A refusal inside $work exits without coming back here; MySQL releases the lock when the request's connection closes.
    $result = $work();
    $database->fetch('SELECT RELEASE_LOCK(?)', array($lockName));
    return $result;
}

function filedPirepId(Database $database, $pilotId, $bidId)
{
    $rows = $database->fetch('SELECT pirepID FROM smartCARS3_FiledFlights WHERE pilotID = ? AND bidID = ?', array($pilotId, $bidId));
    if ($rows === null)
        error(500, 'The flight could not be checked');
    if ($rows === array())
        return null;
    return intval($rows[0]['pirepID']);
}

function recordFiledFlight(Database $database, $pilotId, $bidId, $pirepId)
{
    $now = time();
    runModuleStatement($database, 'DELETE FROM smartCARS3_FiledFlights WHERE filedAt < ?', array($now - FILED_FLIGHT_RETENTION_SECONDS));
    // MySQL 5.7 hands a deleted bid's id out again after a restart, so an older record for it is replaced.
    return runModuleStatement($database, 'INSERT INTO smartCARS3_FiledFlights (pilotID, bidID, pirepID, filedAt) VALUES (?, ?, ?, ?) ON DUPLICATE KEY UPDATE pirepID = VALUES(pirepID), filedAt = VALUES(filedAt)', array($pilotId, $bidId, $pirepId, $now));
}
