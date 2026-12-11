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

SchedulesData::removeBid($bidID);
// removeBid finds the schedule through a join on its aircraft, so it misses one whose aircraft is gone.
$database->execute('UPDATE ' . dbPrefix . 'schedules SET bidid = 0 WHERE id = ? AND bidid = ?', array($bid['routeid'], $bidID));

$database->execute('DELETE FROM ' . dbPrefix . 'schedules WHERE id = ? AND enabled = 0 AND notes = "smartCARS Charter Flight"', array($bid['routeid']));
$database->execute('DELETE FROM smartCARS3_BidAircraft WHERE bidID = ?', array($bidID));
?>
