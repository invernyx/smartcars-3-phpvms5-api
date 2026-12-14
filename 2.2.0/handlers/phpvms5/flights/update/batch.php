<?php
require_once(__DIR__ . '/../../assets/flight-update.php');

define('FLIGHT_UPDATE_BATCH_MAX', 50);

function isJsonList($value)
{
    return is_array($value) && ($value === array() || array_keys($value) === range(0, count($value) - 1));
}

function batchEntryResult(Database $database, $entry)
{
    // json_decode makes {} an empty array, so an empty entry is taken as an object without its fields.
    if (!is_array($entry) || ($entry !== array() && isJsonList($entry)))
        return flightUpdateAnswer(400, 'Each update must be an object', 'invalid_request');
    $token = isset($entry['token']) && is_string($entry['token']) ? trim($entry['token']) : '';
    $session = catchRouteAnswer(function () use ($database, $token) {
        return pilotForSession($database, $token);
    });
    if (isset($session['body']))
        return $session;
    if (!isset($session['pilotID']))
        return flightUpdateAnswer($session['status'], $session['message'], $session['code']);
    if (!isset($entry['update']) || !is_array($entry['update']))
        return flightUpdateAnswer(400, 'The update must be an object', 'invalid_request');
    return applyFlightUpdate($database, $session['pilotID'], $entry['update']);
}

$updates = isset($_POST['updates']) ? $_POST['updates'] : null;
if (!isJsonList($updates) || $updates === array() || count($updates) > FLIGHT_UPDATE_BATCH_MAX) {
    refuse(422, 'updates must be a list of 1 to ' . FLIGHT_UPDATE_BATCH_MAX . ' updates', 'invalid_request');
}

$results = array();
foreach ($updates as $entry) {
    // A failure the single route would have answered with a bare 500 ends only this entry.
    try {
        $result = batchEntryResult($database, $entry);
    } catch (Throwable $e) {
        error_log('smartCARS: a batched flight update failed: ' . $e->getMessage());
        $result = flightUpdateAnswer(500, 'Failed updating flight data');
    }
    $results[] = array('status' => $result['status'], 'body' => (object) $result['body']);
}
echo (json_encode(array('results' => $results)));
