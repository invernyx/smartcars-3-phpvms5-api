<?php
if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
require_once __DIR__ . '/../assets/bids.php';

assertData($_POST, array('bidID' => 'integer', 'aircraftID' => 'integer'));
$bid = requirePilotBid($database, $pilotID, $_POST['bidID']);
requireEnabledAircraft($database, intval($_POST['aircraftID']), 400);

if(!runModuleStatement($database, 'REPLACE INTO smartCARS3_BidAircraft (bidID, aircraftID) VALUES (?, ?)', array($bid['bidid'], intval($_POST['aircraftID']))))
    refuse(500, 'The booking could not be saved', 'booking_failed');
echo(json_encode(array('bidID'=>intval($bid['bidid']))));
?>
