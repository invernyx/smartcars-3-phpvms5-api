<?php
if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
require_once __DIR__ . '/../assets/bids.php';

assertData($_POST, array('bidID'=>'int'));
requirePilotBid($database, $pilotID, $_POST['bidID']);

$chars = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
$trackingID = '';
for ($i = 0; $i < 12; $i++) {
    $trackingID .= $chars[random_int(0, strlen($chars) - 1)];
}

echo(json_encode(array('trackingID'=>$trackingID)));
?>
