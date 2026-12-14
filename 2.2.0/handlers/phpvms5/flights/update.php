<?php
require_once(__DIR__ . '/../assets/flight-update.php');

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}

$result = applyFlightUpdate($database, $pilotID, is_array($_POST) ? $_POST : array());
if ($result['body'] !== array()) {
    http_response_code($result['status']);
    echo (json_encode($result['body']));
}
