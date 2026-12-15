<?php
if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
require_once __DIR__ . '/../assets/bids.php';

assertData($_POST, array('bidID'=>'int'));

$bid = requirePilotBid($database, $pilotID, $_POST['bidID']);
$bidID = intval($bid['bidid']);

if(!removeBidLikeWebsite($database, $pilotID, $bidID, $bid['routeid']))
    error(500, 'The booking could not be removed');

$database->execute('DELETE FROM ' . dbPrefix . 'schedules WHERE id = ? AND enabled = 0 AND notes = "smartCARS Charter Flight"', array($bid['routeid']));
$database->execute('DELETE FROM smartCARS3_BidAircraft WHERE bidID = ?', array($bidID));
?>
