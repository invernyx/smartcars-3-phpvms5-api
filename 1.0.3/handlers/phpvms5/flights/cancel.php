<?php
$database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE timestamp < DATE_SUB(NOW(), INTERVAL 18 HOUR)');

if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
assertData($_POST, array('bidID' => 'integer'));

require_once(__DIR__ . '/../assets/filing.php');

$bidID = intval($_POST['bidID']);

withBidLock($database, $bidID, function () use ($database, $pilotID, $bidID) {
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
