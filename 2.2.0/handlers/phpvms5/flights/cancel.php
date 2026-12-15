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

withPilotFlightsLock($database, $pilotID, $flight, function () use ($database, $pilotID, $flight) {
    $bidID = $flight['bidID'];
    // A uuid names one attempt of a booking; a bidID alone, or with a uuid the module does not know, cancels the
    // booking's flight, as 1.0.x did.
    $isOneAttempt = $flight['row'] !== null && ($bidID === null || $flight['isUuidSent']);
    $row = $isOneAttempt ? lockedFlightRow($database, $pilotID, $flight['row']) : currentBidFlight($database, $pilotID, $bidID);
    $row = bookingFlightRow($database, $pilotID, $bidID, $row);
    if ($row !== null) {
        if ($row['state'] === 'filed')
            refuse(409, 'This flight has already been filed', 'flight_already_filed');
        if ($row['state'] === 'cancelled')
            return;
        // Its PIREP may be in: a retried flights/complete finds it, a cancel would lose it.
        if ($row['state'] === 'unconfirmed')
            refuse(409, 'This flight is not in progress', 'flight_not_in_progress');
        $isBidGone = false;
        if ($bidID !== null) {
            $bids = $database->fetch('SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
            if ($bids === null)
                error(500, 'The flight could not be checked');
            $isBidGone = $bids === array();
            if ($isBidGone && filedPirepId($database, $pilotID, $bidID) !== null)
                refuse(409, 'This flight has already been filed', 'flight_already_filed');
        }
        // The positions go first: a cancelled flight answers a retry without cleaning up again.
        $arePositionsDeleted = $isOneAttempt
            ? runModuleStatement($database, 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND uuid = ?', array($pilotID, $row['uuid']))
            : runModuleStatement($database, 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND bidID = ?', array($pilotID, $bidID));
        if (!$arePositionsDeleted)
            error(500, 'The flight could not be cancelled');
        $isMarked = $isOneAttempt
            ? markFlight($database, $pilotID, $row['uuid'], 'cancelled', null)
            : markBidFlights($database, $pilotID, $bidID, 'cancelled', null);
        if (!$isMarked)
            error(500, 'The flight could not be cancelled');
        // A call that sends the bidID keeps 1.0.x's answer for a bid removed without filing.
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

    if (!runModuleStatement($database, 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID = ? AND bidID = ?', array($pilotID, $bidID)))
        error(500, 'The flight could not be cancelled');
});
?>
