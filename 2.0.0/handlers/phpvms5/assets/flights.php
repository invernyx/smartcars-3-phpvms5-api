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
