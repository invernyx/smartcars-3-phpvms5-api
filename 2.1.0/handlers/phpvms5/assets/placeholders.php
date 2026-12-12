<?php
require_once(__DIR__ . '/bids.php');
require_once(__DIR__ . '/core-input.php');
require_once(__DIR__ . '/locks.php');

define('FREE_FLIGHT_AIRPORT', 'XXXX');
define('FREE_FLIGHT_AIRPORT_NAME', 'Unknown / off-field');
define('FREE_FLIGHT_AIRCRAFT_REGISTRATION', 'SC-FREE');
define('FREE_FLIGHT_AIRCRAFT_NAME', 'Unknown aircraft');
define('FREE_FLIGHT_AIRCRAFT_ICAO', 'ZZZZ');
define('FREE_FLIGHT_AIRPORT_MAX_LENGTH', 4);
define('FREE_FLIGHT_NUMBER_MAX_LENGTH', 10);
define('FREE_FLIGHT_DEFAULT_NUMBER', 'FREE');

// Answers true when the lock is held, false on a timeout, null when MySQL could not be asked.
function lockFreeFlights(Database $database, $name)
{
    try {
        $lock = $database->fetch('SELECT GET_LOCK(?, ?) AS isObtained', array(moduleLockName($name), BID_LOCK_TIMEOUT_SECONDS));
    } catch (Exception $e) {
        error_log('smartCARS: the ' . $name . ' lock could not be taken: ' . $e->getMessage());
        return null;
    }
    if ($lock === null)
        return null;
    return intval($lock[0]['isObtained']) === 1;
}

function unlockFreeFlights(Database $database, $name)
{
    try {
        $database->fetch('SELECT RELEASE_LOCK(?)', array(moduleLockName($name)));
    } catch (Exception $e) {
        error_log('smartCARS: the ' . $name . ' lock could not be released: ' . $e->getMessage());
    }
}

function freeFlightAircraftId(Database $database)
{
    $rows = fetchBidRows($database, 'SELECT id FROM ' . dbPrefix . 'aircraft WHERE registration = ? ORDER BY id ASC LIMIT 1', array(FREE_FLIGHT_AIRCRAFT_REGISTRATION));
    return $rows === array() ? null : intval($rows[0]['id']);
}

function hasFreeFlightAirport(Database $database)
{
    return fetchBidRows($database, 'SELECT id FROM ' . dbPrefix . 'airports WHERE icao = ?', array(FREE_FLIGHT_AIRPORT)) !== array();
}

// Takes its own lock when a row is missing, so it is called outside any other module lock.
function ensureFreeFlightPlaceholders(Database $database, &$isBusy = null)
{
    $isBusy = false;
    $aircraftId = freeFlightAircraftId($database);
    if ($aircraftId !== null && hasFreeFlightAirport($database))
        return array('airport' => FREE_FLIGHT_AIRPORT, 'aircraftID' => $aircraftId);

    $lock = lockFreeFlights($database, 'free_placeholders');
    if ($lock !== true) {
        $isBusy = $lock === false;
        return false;
    }
    $isAirportReady = hasFreeFlightAirport($database) || runModuleStatement(
        $database,
        'INSERT IGNORE INTO ' . dbPrefix . 'airports (icao, name, country, lat, lng, hub, fuelprice, chartlink) VALUES (?, ?, ?, 0, 0, 0, 0, ?)',
        array(FREE_FLIGHT_AIRPORT, FREE_FLIGHT_AIRPORT_NAME, '', '')
    );
    $aircraftId = freeFlightAircraftId($database);
    // The aircraft table has no unique registration, so the lock is what keeps a second placeholder out.
    if ($aircraftId === null && runModuleStatement(
        $database,
        'INSERT INTO ' . dbPrefix . 'aircraft (icao, name, fullname, registration, downloadlink, imagelink, `range`, weight, cruise, maxpax, maxcargo, minrank, ranklevel, enabled) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, 0, 0)',
        array(FREE_FLIGHT_AIRCRAFT_ICAO, FREE_FLIGHT_AIRCRAFT_ICAO, FREE_FLIGHT_AIRCRAFT_NAME, FREE_FLIGHT_AIRCRAFT_REGISTRATION, '', '', '0', '0', '0')
    ))
        $aircraftId = freeFlightAircraftId($database);
    unlockFreeFlights($database, 'free_placeholders');

    if (!$isAirportReady || $aircraftId === null) {
        error_log('smartCARS: the free flight placeholders could not be created');
        return false;
    }
    return array('airport' => FREE_FLIGHT_AIRPORT, 'aircraftID' => $aircraftId);
}

function freeFlightAirport(Database $database, $ident)
{
    if (!is_string($ident))
        return null;
    $ident = strtoupper(trim($ident));
    if ($ident === '' || strlen($ident) > FREE_FLIGHT_AIRPORT_MAX_LENGTH)
        return null;
    $rows = fetchBidRows($database, 'SELECT icao FROM ' . dbPrefix . 'airports WHERE icao = ?', array($ident));
    return $rows === array() ? null : strtoupper($rows[0]['icao']);
}

// smartCARS takes a free flight's number from the FMS, the callsign or the registration, so other characters are dropped rather than refused.
function cleanFreeFlightNumber($number)
{
    return substr(preg_replace(FLIGHT_NUMBER_UNSAFE_CHARACTERS, '', trim($number)), 0, FREE_FLIGHT_NUMBER_MAX_LENGTH);
}
