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

function otherBidsOnFlight(Database $database, $pilotId, $bidId, $code, $flightNumber)
{
    $bids = $database->fetch('SELECT b.bidid, b.pilotid, b.routeid, b.dateadded FROM ' . dbPrefix . 'bids b INNER JOIN ' . dbPrefix . 'schedules s ON s.id = b.routeid WHERE b.pilotid = ? AND s.code = ? AND s.flightnum = ? AND b.bidid <> ?', array($pilotId, $code, $flightNumber, $bidId));
    if ($bids === null)
        error(500, 'The flight could not be checked');
    return $bids;
}

function restoreRemovedBids(Database $database, array $bids)
{
    foreach ($bids as $bid) {
        $remaining = $database->fetch('SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid = ?', array($bid['bidid']));
        if ($remaining === null) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' could not be checked after filing');
            continue;
        }
        if ($remaining !== array())
            continue;
        // A complete of that bid running at the same time filed it.
        if (filedPirepId($database, $bid['pilotid'], $bid['bidid']) !== null)
            continue;
        runModuleStatement($database, 'INSERT INTO ' . dbPrefix . 'bids (bidid, pilotid, routeid, dateadded) VALUES (?, ?, ?, ?)', array($bid['bidid'], $bid['pilotid'], $bid['routeid'], $bid['dateadded']));
        runModuleStatement($database, 'UPDATE ' . dbPrefix . 'schedules SET bidid = ? WHERE id = ? AND bidid = 0', array($bid['bidid'], $bid['routeid']));
    }
}
