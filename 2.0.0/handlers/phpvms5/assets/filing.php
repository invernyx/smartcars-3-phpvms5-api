<?php

define('FILED_FLIGHT_RETENTION_SECONDS', 7 * 24 * 3600);
define('BID_LOCK_TIMEOUT_SECONDS', 10);

function withBidLock(Database $database, $bidId, callable $work)
{
    // GET_LOCK names are server-wide, so the database name keeps two sites on one MySQL server apart.
    $lockName = 'smartcars_' . substr(md5(dbName), 0, 8) . '_bid_' . intval($bidId);
    $lock = $database->fetch('SELECT GET_LOCK(?, ?) AS isObtained', array($lockName, BID_LOCK_TIMEOUT_SECONDS));
    if ($lock === null)
        error(500, 'The flight could not be locked');
    if (intval($lock[0]['isObtained']) !== 1)
        refuse(409, 'This flight is being filed, try again in a moment', 'flight_busy');

    // A refusal inside $work exits without coming back here; MySQL releases the lock when the request's connection closes.
    $result = $work();
    try {
        $database->fetch('SELECT RELEASE_LOCK(?)', array($lockName));
    } catch (Exception $e) {
        error_log('smartCARS: the lock on bid ' . intval($bidId) . ' could not be released: ' . $e->getMessage());
    }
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

function fetchAfterFiling(Database $database, $query, $parameters)
{
    try {
        return $database->fetch($query, $parameters);
    } catch (Exception $e) {
        error_log('smartCARS: ' . $query . ' failed: ' . $e->getMessage());
        return null;
    }
}

function restoreRemovedBids(Database $database, array $bids, $code, $flightNumber, $pirepId)
{
    foreach ($bids as $bid) {
        $remaining = fetchAfterFiling($database, 'SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid = ?', array($bid['bidid']));
        if ($remaining === null) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' could not be checked after filing');
            continue;
        }
        if ($remaining !== array())
            continue;
        // A complete of that bid running at the same time filed it.
        $filed = fetchAfterFiling($database, 'SELECT pirepID FROM smartCARS3_FiledFlights WHERE pilotID = ? AND bidID = ?', array($bid['pilotid'], $bid['bidid']));
        if ($filed === null) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' was not restored: its filing could not be checked');
            continue;
        }
        if ($filed !== array())
            continue;
        // A complete of that bid whose filing record failed leaves only its PIREP, filed after the bid was booked.
        $laterPireps = fetchAfterFiling($database, 'SELECT pirepid FROM ' . dbPrefix . 'pireps WHERE pilotid = ? AND code = ? AND flightnum = ? AND pirepid <> ? AND submitdate >= ? LIMIT 1', array($bid['pilotid'], $code, $flightNumber, $pirepId, $bid['dateadded']));
        if ($laterPireps === null) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' was not restored: the PIREPs of its flight could not be checked');
            continue;
        }
        if ($laterPireps !== array()) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' was not restored: a PIREP of its flight was filed after it was booked');
            continue;
        }
        runModuleStatement($database, 'INSERT INTO ' . dbPrefix . 'bids (bidid, pilotid, routeid, dateadded) VALUES (?, ?, ?, ?)', array($bid['bidid'], $bid['pilotid'], $bid['routeid'], $bid['dateadded']));
        runModuleStatement($database, 'UPDATE ' . dbPrefix . 'schedules SET bidid = ? WHERE id = ? AND bidid = 0', array($bid['bidid'], $bid['routeid']));
    }
}
