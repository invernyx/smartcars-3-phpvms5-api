<?php
if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
require_once __DIR__ . '/../assets/bids.php';

assertData($_POST, array('flightID' => 'string'));

$aircraftID = null;
if(isset($_POST['aircraftID']))
{
    assertData($_POST, array('aircraftID' => 'integer'));
    $aircraftID = intval($_POST['aircraftID']);
}

$schedule = fetchBidRows($database, 'SELECT id FROM ' . dbPrefix . 'schedules WHERE id = ? AND enabled = 1', array($_POST['flightID']));
if($schedule === array())
{
    refuse(404, 'A flight with this ID could not be found', 'invalid_request');
}

if($aircraftID !== null)
    requireEnabledAircraft($database, $aircraftID, 400);

$bidid = addBidLikeWebsite($database, $pilotID, intval($schedule[0]['id']));
if(is_array($bidid))
    refuse($bidid[0], $bidid[1], $bidid[2]);

if($aircraftID !== null)
    $database->execute('INSERT INTO smartCARS3_BidAircraft (bidID, aircraftID) VALUES (?, ?)', array($bidid, $aircraftID));

echo(json_encode(array('bidID'=>$bidid)));
?>
