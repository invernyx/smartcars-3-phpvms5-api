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
    $row = lockedRequestedRow($database, $pilotID, $flight);
    if ($row !== null) {
        if ($row['state'] === 'filed')
            refuse(409, 'This flight has already been filed', 'flight_already_filed');
        if ($row['state'] === 'cancelled')
            return;
        $isBidGone = false;
        if ($bidID !== null) {
            $bids = $database->fetch('SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
            if ($bids === null)
                error(500, 'The flight could not be checked');
            $isBidGone = $bids === array();
            if ($isBidGone && filedPirepId($database, $pilotID, $bidID) !== null)
                refuse(409, 'This flight has already been filed', 'flight_already_filed');
        }
        // A uuid names one attempt of a booking; a bidID alone cancels the booking's flight, as 2.0.0 did.
        $isOneAttempt = $bidID === null || $flight['isUuidSent'];
        $isMarked = $isOneAttempt
            ? markFlight($database, $pilotID, $row['uuid'], 'cancelled', null)
            : markBidFlights($database, $pilotID, $bidID, 'cancelled', null);
        if (!$isMarked)
            error(500, 'The flight could not be cancelled');
        if ($isOneAttempt)
            $database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND uuid = ?', array($pilotID, $row['uuid']));
        else
            $database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND bidID = ?', array($pilotID, $bidID));
        // A call that sends the bidID keeps 2.0.0's answer for a bid removed without filing.
        if ($isBidGone && $flight['isBidSent'])
            refuse(404, 'There is no ongoing flight', 'no_active_flight');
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
