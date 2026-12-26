<?php
if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
require_once __DIR__ . '/../assets/bids.php';
require_once __DIR__ . '/../assets/flights.php';

assertData($_POST, array('bidID'=>'int'));
requirePilotBid($database, $pilotID, $_POST['bidID']);
purgeFlights($database);
$bidID = intval($_POST['bidID']);
// A booking phpVMS kept while filing another of its flight number may hold a flight whose PIREP may be in. Not under
// the pilot lock: a flight started beside an attempt left unconfirmed meanwhile is settled through that attempt by
// any complete of the booking, and its cancel is refused.
if (unconfirmedBidFlight($database, $pilotID, $bidID) !== null)
    refuse(409, 'The PIREP may have been filed, check the PIREPs before filing again', 'pirep_unconfirmed');

$trackingID = createFlight($database, array('pilotID' => $pilotID, 'bidID' => $bidID, 'kind' => 'booked'));
if ($trackingID === false)
    error(500, 'The flight could not be started');

echo(json_encode(array('trackingID'=>$trackingID)));
?>
