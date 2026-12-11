<?php
require_once(__DIR__ . '/filing.php');

define('TRACKING_ID_LENGTH', 12);
define('TRACKING_ID_CHARACTERS', '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ');
define('OPEN_FLIGHT_RETENTION_SECONDS', 48 * 3600);
define('CLOSED_FLIGHT_RETENTION_SECONDS', 7 * 24 * 3600);

function isTrackingId($value)
{
    return is_string($value) && preg_match('/\A[\x20-\x7e]{1,64}\z/', $value) === 1;
}

function newTrackingId()
{
    $trackingId = '';
    for ($i = 0; $i < TRACKING_ID_LENGTH; $i++)
        $trackingId .= TRACKING_ID_CHARACTERS[random_int(0, strlen(TRACKING_ID_CHARACTERS) - 1)];
    return $trackingId;
}

function createFlight(Database $database, array $fields)
{
    $now = time();
    $row = array(
        'uuid' => newTrackingId(),
        'pilotID' => intval($fields['pilotID']),
        'bidID' => isset($fields['bidID']) ? intval($fields['bidID']) : null,
        'kind' => $fields['kind'] === 'free' ? 'free' : 'booked',
        'state' => 'open',
        'createdAt' => $now,
        'updatedAt' => $now,
    );
    foreach (array('code', 'flightnum', 'depicao', 'arricao', 'route') as $name)
        $row[$name] = isset($fields[$name]) ? (string) $fields[$name] : null;
    foreach (array('aircraftID', 'cruise') as $name)
        $row[$name] = isset($fields[$name]) ? intval($fields[$name]) : null;
    // Database prepares outside its try, so a statement the server rejects throws instead of answering null.
    try {
        if ($database->insert('smartCARS3_Flights', $row) === true)
            return $row['uuid'];
    } catch (Exception $e) {
        error_log('smartCARS: writing a flight row failed: ' . $e->getMessage());
    }
    error_log('smartCARS: the flight row for pilot ' . $row['pilotID'] . ' could not be written');
    return false;
}

function findFlight(Database $database, $pilotId, $uuid)
{
    if (!isTrackingId($uuid))
        return null;
    try {
        $rows = $database->fetch('SELECT * FROM smartCARS3_Flights WHERE uuid = ? AND pilotID = ?', array($uuid, $pilotId));
    } catch (Exception $e) {
        error_log('smartCARS: reading a flight row failed: ' . $e->getMessage());
        $rows = null;
    }
    if ($rows === null) {
        error_log('smartCARS: the flight row of pilot ' . intval($pilotId) . ' could not be read');
        return false;
    }
    foreach ($rows as $row) {
        // ascii_bin still ignores trailing spaces, so the exact match is made here.
        if ($row['uuid'] === $uuid)
            return $row;
    }
    return null;
}

function resolveFlight(Database $database, $pilotId, $uuid, $bidId)
{
    $row = $uuid === null ? null : findFlight($database, $pilotId, $uuid);
    if ($row === false)
        error(500, 'The flight could not be checked');
    if ($row === null)
        return array('row' => null, 'bidID' => $bidId === null ? null : intval($bidId));
    $rowBidId = $row['bidID'] === null ? null : intval($row['bidID']);
    if ($bidId !== null && $rowBidId !== intval($bidId))
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    return array('row' => $row, 'bidID' => $rowBidId);
}

function withFlightLock(Database $database, array $resolved, callable $callback)
{
    if ($resolved['bidID'] !== null)
        return withBidLock($database, $resolved['bidID'], $callback);
    if ($resolved['row'] === null)
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    $uuid = $resolved['row']['uuid'];
    // A tracking id may be 64 characters, too long for a GET_LOCK name with the site prefix.
    return withModuleLock($database, 'flight_' . md5($uuid), 'flight ' . $uuid, $callback);
}

function markFlight(Database $database, $pilotId, $uuid, $state, $pirepId)
{
    if (!in_array($state, array('open', 'filed', 'cancelled'), true))
        return false;
    return runModuleStatement(
        $database,
        'UPDATE smartCARS3_Flights SET state = ?, pirepID = ?, updatedAt = ? WHERE uuid = ? AND pilotID = ?',
        array($state, $pirepId === null ? null : intval($pirepId), time(), $uuid, intval($pilotId))
    );
}

function purgeFlights(Database $database)
{
    $now = time();
    $isOpenPurged = runModuleStatement($database, "DELETE FROM smartCARS3_Flights WHERE state = 'open' AND updatedAt < ?", array($now - OPEN_FLIGHT_RETENTION_SECONDS));
    $isClosedPurged = runModuleStatement($database, "DELETE FROM smartCARS3_Flights WHERE state IN ('filed', 'cancelled') AND updatedAt < ?", array($now - CLOSED_FLIGHT_RETENTION_SECONDS));
    return $isOpenPurged && $isClosedPurged;
}

function requestedFlight(Database $database, $pilotId, array $input)
{
    $bidId = null;
    if (isset($input['bidID'])) {
        assertData($input, array('bidID' => 'int'));
        $bidId = intval($input['bidID']);
    }
    $uuid = isset($input['uuid']) ? $input['uuid'] : null;
    if ($uuid === null && $bidId !== null) {
        $row = openBidFlight($database, $pilotId, $bidId);
        if ($row !== null)
            return array('row' => $row, 'bidID' => $bidId, 'isUuidSent' => false, 'isBidSent' => true);
    }
    $resolved = resolveFlight($database, $pilotId, $uuid, $bidId);
    $resolved['isUuidSent'] = $uuid !== null;
    $resolved['isBidSent'] = $bidId !== null;
    return $resolved;
}

function lockedRequestedRow(Database $database, $pilotId, array $resolved)
{
    if ($resolved['row'] === null)
        return null;
    // A row found by its bid alone may have been closed by a call that held the lock first: the bid path then answers.
    if (!$resolved['isUuidSent'])
        return openBidFlight($database, $pilotId, $resolved['bidID']);
    return lockedFlightRow($database, $pilotId, $resolved['row']);
}

function readRows(Database $database, $query, array $parameters)
{
    // Database prepares outside its try, so a statement the server rejects throws instead of answering null.
    try {
        $rows = $database->fetch($query, $parameters);
    } catch (Exception $e) {
        error_log('smartCARS: ' . $query . ' failed: ' . $e->getMessage());
        return null;
    }
    if ($rows === null)
        error_log('smartCARS: ' . $query . ' failed');
    return $rows;
}

function openBidFlight(Database $database, $pilotId, $bidId)
{
    $rows = readRows($database, "SELECT * FROM smartCARS3_Flights WHERE pilotID = ? AND bidID = ? AND state = 'open' ORDER BY createdAt DESC, updatedAt DESC, uuid DESC LIMIT 1", array(intval($pilotId), intval($bidId)));
    if ($rows === null)
        error(500, 'The flight could not be checked');
    return $rows === array() ? null : $rows[0];
}

function markBidFlights(Database $database, $pilotId, $bidId, $state, $pirepId)
{
    if (!in_array($state, array('filed', 'cancelled'), true))
        return false;
    return runModuleStatement(
        $database,
        "UPDATE smartCARS3_Flights SET state = ?, pirepID = ?, updatedAt = ? WHERE pilotID = ? AND bidID = ? AND state = 'open'",
        array($state, $pirepId === null ? null : intval($pirepId), time(), intval($pilotId), intval($bidId))
    );
}

function refuseUnnamedFlight(array $resolved)
{
    if ($resolved['isUuidSent'])
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    refuse(400, 'A uuid or a bidID is required', 'invalid_request');
}

function lockedFlightRow(Database $database, $pilotId, array $row)
{
    $locked = findFlight($database, $pilotId, $row['uuid']);
    if ($locked === false)
        error(500, 'The flight could not be checked');
    if ($locked === null)
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    return $locked;
}

function touchFlight(Database $database, $pilotId, $uuid)
{
    return runModuleStatement($database, "UPDATE smartCARS3_Flights SET updatedAt = ? WHERE uuid = ? AND pilotID = ? AND state = 'open'", array(time(), $uuid, intval($pilotId)));
}

function isKnownAirport(Database $database, $icao)
{
    if (!is_string($icao) || preg_match('/\A[A-Z0-9]{1,4}\z/', $icao) !== 1)
        return false;
    $rows = readRows($database, 'SELECT icao FROM ' . dbPrefix . 'airports WHERE icao = ?', array($icao));
    if ($rows === null)
        error(500, 'The airport could not be checked');
    return $rows !== array();
}

function plannedArrival(Database $database, $pilotId, array $row)
{
    if ($row['bidID'] === null)
        return $row['arricao'] === null ? null : strtoupper($row['arricao']);
    $rows = readRows($database, 'SELECT s.arricao FROM ' . dbPrefix . 'schedules s INNER JOIN ' . dbPrefix . 'bids b ON b.routeid = s.id WHERE b.bidid = ? AND b.pilotid = ?', array(intval($row['bidID']), intval($pilotId)));
    if ($rows === null)
        error(500, 'The flight could not be checked');
    return $rows === array() ? null : strtoupper($rows[0]['arricao']);
}

function setFlightDiversion(Database $database, $pilotId, $uuid, $diversion)
{
    return runModuleStatement($database, 'UPDATE smartCARS3_Flights SET diversion = ?, updatedAt = ? WHERE uuid = ? AND pilotID = ?', array($diversion, time(), $uuid, intval($pilotId)));
}

function filedArrival(Database $database, $row, $plannedArrival)
{
    $plannedArrival = strtoupper($plannedArrival);
    if ($row === null || $row['diversion'] === null)
        return $plannedArrival;
    $diversion = strtoupper($row['diversion']);
    if ($diversion === $plannedArrival)
        return $plannedArrival;
    // phpVMS 5 asks an outside service for an airport it does not know, from inside the filing.
    if (!isKnownAirport($database, $diversion)) {
        error_log('smartCARS: flight ' . $row['uuid'] . ' files its planned arrival: the diversion airport ' . $diversion . ' is no longer known');
        return $plannedArrival;
    }
    return $diversion;
}
