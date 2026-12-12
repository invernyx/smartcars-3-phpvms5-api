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
$trackingID = createFlight($database, array('pilotID' => $pilotID, 'bidID' => intval($_POST['bidID']), 'kind' => 'booked'));
if ($trackingID === false)
    error(500, 'The flight could not be started');

echo(json_encode(array('trackingID'=>$trackingID)));
?>
