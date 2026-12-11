<?php
$database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE timestamp < DATE_SUB(NOW(), INTERVAL 18 HOUR)');

if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}

require_once(__DIR__ . '/../assets/filing.php');
require_once(__DIR__ . '/../assets/flights.php');

$flight = requestedFlight($database, $pilotID, $_POST);
if ($flight['row'] === null && $flight['bidID'] === null) {
    if ($flight['isUuidSent'])
        exit;
    refuseUnnamedFlight($flight);
}

withFlightLock($database, $flight, function () use ($database, $pilotID, $flight) {
    $bidID = $flight['bidID'];
    if ($flight['row'] !== null) {
        $row = lockedFlightRow($database, $pilotID, $flight['row']);
        if ($row['state'] === 'filed')
            refuse(409, 'This flight has already been filed', 'flight_already_filed');
        if ($row['state'] === 'cancelled')
            return;
        if ($bidID !== null && filedPirepId($database, $pilotID, $bidID) !== null) {
            $bids = $database->fetch('SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
            if ($bids === null)
                error(500, 'The flight could not be checked');
            if ($bids === array())
                refuse(409, 'This flight has already been filed', 'flight_already_filed');
        }
        $isMarked = $bidID === null
            ? markFlight($database, $pilotID, $row['uuid'], 'cancelled', null)
            : markBidFlights($database, $pilotID, $bidID, 'cancelled', null);
        if (!$isMarked)
            error(500, 'The flight could not be cancelled');
        if ($bidID === null)
            $database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND uuid = ?', array($pilotID, $row['uuid']));
        else
            $database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND bidID = ?', array($pilotID, $bidID));
        return;
    }

    $bids = $database->fetch('SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
    if ($bids === null)
        error(500, 'The flight could not be checked');
    if ($bids === array()) {
        if (filedPirepId($database, $pilotID, $bidID) !== null)
            refuse(409, 'This flight has already been filed', 'flight_already_filed');
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    }

    $database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND bidID = ?', array($pilotID, $bidID));
});
?>
