<?php
if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}

require_once(__DIR__ . '/../assets/config.php');
require_once(__DIR__ . '/../assets/filing.php');
require_once(__DIR__ . '/../assets/flights.php');

$row = isset($_POST['uuid']) ? findFlight($database, $pilotID, $_POST['uuid']) : null;
if ($row === false) {
    error(500, 'The flight could not be checked');
}
if ($row === null) {
    refuse(404, 'There is no ongoing flight', 'no_active_flight');
}
$flight = array('row' => $row, 'bidID' => $row['bidID'] === null ? null : intval($row['bidID']));

withPilotFlightsLock($database, $pilotID, $flight, function () use ($database, $pilotID, $flight) {
    $row = lockedFlightRow($database, $pilotID, $flight['row']);
    if ($row['state'] !== 'open')
        refuse(409, 'This flight is not in progress', 'flight_not_in_progress');
    if (!diversionsEnabled())
        refuse(422, 'Diversion handling is disabled for this VA', 'diversion_disabled');

    $airport = isset($_POST['airport']) && is_string($_POST['airport']) ? strtoupper(trim($_POST['airport'])) : '';
    if (!isKnownAirport($database, $airport))
        refuse(422, 'Unknown airport', 'unknown_airport');

    $plannedArrival = plannedArrival($database, $pilotID, $row);
    if ($plannedArrival === null)
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    if (!setFlightDiversion($database, $pilotID, $row['uuid'], $airport === $plannedArrival ? null : $airport))
        error(500, 'The diversion could not be saved');
});

echo (json_encode(array('status' => 200)));
