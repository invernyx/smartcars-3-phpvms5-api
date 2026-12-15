<?php
require_once(__DIR__ . '/../../assets/flight-update.php');

define('FLIGHT_UPDATE_BATCH_MAX', 50);
define('FLIGHT_UPDATE_BATCH_MAX_INVALID_TOKENS', 3);

function isJsonList($value)
{
    return is_array($value) && ($value === array() || array_keys($value) === range(0, count($value) - 1));
}

function isBatchEntryObject($entry)
{
    // json_decode makes {} an empty array, so an empty entry is taken as an object without its fields.
    return is_array($entry) && ($entry === array() || !isJsonList($entry));
}

function batchEntrySession(Database $database, $entry)
{
    if (!isBatchEntryObject($entry))
        return null;
    $token = isset($entry['token']) && is_string($entry['token']) ? trim($entry['token']) : '';
    return catchRouteAnswer(function () use ($database, $token) {
        return pilotForSession($database, $token);
    });
}

function isInvalidTokenSession($session)
{
    return is_array($session) && !isset($session['body']) && !isset($session['pilotID']) && $session['status'] === 401;
}

function batchEntryResult(Database $database, $entry, $session)
{
    if ($session instanceof Throwable)
        throw $session;
    if (!isBatchEntryObject($entry))
        return flightUpdateAnswer(400, 'Each update must be an object', 'invalid_request');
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

// Every token is checked before any entry is applied, so one request cannot be used to try many guessed tokens.
$sessions = array();
$invalidTokenCount = 0;
foreach ($updates as $index => $entry) {
    try {
        $sessions[$index] = batchEntrySession($database, $entry);
    } catch (Throwable $e) {
        $sessions[$index] = $e;
    }
    if (isInvalidTokenSession($sessions[$index]))
        $invalidTokenCount++;
}
if ($invalidTokenCount > FLIGHT_UPDATE_BATCH_MAX_INVALID_TOKENS) {
    refuse(401, 'More than ' . FLIGHT_UPDATE_BATCH_MAX_INVALID_TOKENS . ' updates carry an invalid session', 'too_many_invalid_tokens');
}

$results = array();
foreach ($updates as $index => $entry) {
    // A failure the single route would have answered with a bare 500 ends only this entry.
    try {
        $result = batchEntryResult($database, $entry, $sessions[$index]);
    } catch (Throwable $e) {
        error_log('smartCARS: a batched flight update failed: ' . $e->getMessage());
        $result = flightUpdateAnswer(500);
    }
    $results[] = array('status' => $result['status'], 'body' => (object) $result['body']);
}
echo (json_encode(array('results' => $results)));
