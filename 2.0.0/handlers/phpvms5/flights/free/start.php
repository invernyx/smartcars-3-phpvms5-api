<?php
if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
require_once __DIR__ . '/../../assets/config.php';
require_once __DIR__ . '/../../assets/flights.php';
require_once __DIR__ . '/../../assets/placeholders.php';

define('FREE_FLIGHT_NUMBER_MAX_LENGTH', 10);
define('FREE_FLIGHT_DUPLICATE_SECONDS', 600);

function freeStartInteger($value)
{
    if (is_int($value))
        return $value;
    return is_string($value) && preg_match('/\A-?\d+\z/', $value) === 1 ? intval($value) : null;
}

function isWaypointList($value)
{
    if (!is_array($value) || ($value !== array() && array_keys($value) !== range(0, count($value) - 1)))
        return false;
    foreach ($value as $waypoint) {
        if (!is_string($waypoint))
            return false;
    }
    return true;
}

if (!freeFlightsEnabled())
    refuse(422, 'Free flights are disabled for this VA', 'free_flights_disabled');
$placeholders = ensureFreeFlightPlaceholders($database, $isPlaceholderLockBusy);
if ($placeholders === false && $isPlaceholderLockBusy)
    refuse(503, 'Another free flight start is still running', 'start_in_progress');
if ($placeholders === false)
    error(500, 'The free flight could not be started');

$input = is_array($_POST) ? $_POST : array();
$flightNumber = isset($input['flightNumber']) && is_string($input['flightNumber']) ? trim($input['flightNumber']) : '';
if ($flightNumber === '' || strlen($flightNumber) > FREE_FLIGHT_NUMBER_MAX_LENGTH)
    refuse(422, 'flightNumber must be 1 to ' . FREE_FLIGHT_NUMBER_MAX_LENGTH . ' characters', 'invalid_request');
$departureInput = isset($input['departure']) ? $input['departure'] : null;
if (!is_string($departureInput) || trim($departureInput) === '')
    refuse(422, 'departure is required', 'invalid_request');
$arrivalInput = isset($input['arrival']) ? $input['arrival'] : null;
if ($arrivalInput !== null && !is_string($arrivalInput))
    refuse(422, 'arrival must be an ICAO code', 'invalid_request');
$aircraftInput = isset($input['aircraftID']) ? $input['aircraftID'] : null;
$aircraftId = $aircraftInput === null ? $placeholders['aircraftID'] : freeStartInteger($aircraftInput);
if ($aircraftId === null)
    refuse(422, 'aircraftID must be an integer', 'invalid_request');
$route = isset($input['route']) ? $input['route'] : null;
if ($route !== null && !isWaypointList($route))
    refuse(422, 'route must be a list of waypoints', 'invalid_request');
$cruiseInput = isset($input['cruise']) ? $input['cruise'] : null;
$cruise = $cruiseInput === null ? null : freeStartInteger($cruiseInput);
if ($cruiseInput !== null && $cruise === null)
    refuse(422, 'cruise must be an integer', 'invalid_request');
if ($cruise !== null && ($cruise <= 0 || $cruise > MYSQL_INT_MAX))
    $cruise = null;

$departure = freeFlightAirport($database, $departureInput);
if ($departure === null)
    refuse(422, 'Unknown departure airport', 'unknown_departure_airport');
// No arrival is the unknown airport, as phpVMS 7 files it.
$arrival = $arrivalInput === null || trim($arrivalInput) === '' ? FREE_FLIGHT_AIRPORT : freeFlightAirport($database, $arrivalInput);
if ($arrival === null)
    refuse(422, 'Unknown arrival airport', 'unknown_arrival_airport');

if ($aircraftId !== $placeholders['aircraftID']) {
    $aircraft = fetchBidRows($database, 'SELECT enabled, ranklevel FROM ' . dbPrefix . 'aircraft WHERE id = ?', array($aircraftId));
    if ($aircraft === array() || intval($aircraft[0]['enabled']) !== 1)
        refuse(409, 'Aircraft ' . $aircraftId . ' not found', 'aircraft_not_available');
    if (Config::Get('RESTRICT_AIRCRAFT_RANKS') === true && intval($aircraft[0]['ranklevel']) > intval($pilot['ranklevel']))
        refuse(409, 'Aircraft ' . $aircraftId . ' cannot be flown: the pilot\'s rank does not allow it', 'aircraft_not_allowed');
}

purgeFlights($database);

$lockName = 'free_start_' . $pilotID;
$lock = lockFreeFlights($database, $lockName);
if ($lock === null)
    error(500, 'The free flight could not be started');
if ($lock === false)
    refuse(503, 'Another free flight start is still running', 'start_in_progress');

// A start retried after a lost answer gets the flight it already created.
$duplicate = fetchBidRows(
    $database,
    "SELECT uuid FROM smartCARS3_Flights WHERE pilotID = ? AND kind = 'free' AND state = 'open' AND BINARY flightnum = ? AND depicao = ? AND arricao = ? AND createdAt >= ? ORDER BY createdAt DESC LIMIT 1",
    array($pilotID, $flightNumber, $departure, $arrival, time() - FREE_FLIGHT_DUPLICATE_SECONDS)
);
if ($duplicate !== array()) {
    $trackingID = $duplicate[0]['uuid'];
} else {
    $trackingID = createFlight($database, array(
        'pilotID' => $pilotID,
        'bidID' => null,
        'kind' => 'free',
        'code' => null,
        'flightnum' => $flightNumber,
        'depicao' => $departure,
        'arricao' => $arrival,
        'aircraftID' => $aircraftId,
        'route' => $route === null || $route === array() ? null : implode(' ', $route),
        'cruise' => $cruise,
    ));
}
unlockFreeFlights($database, $lockName);
if ($trackingID === false)
    error(500, 'The free flight could not be started');

echo(json_encode(array('trackingID' => $trackingID)));
