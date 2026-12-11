<?php
require_once(__DIR__ . '/../assets/charter.php');
require_once(__DIR__ . '/../assets/client.php');
require_once(__DIR__ . '/../assets/units.php');
require_once(__DIR__ . '/../assets/flights.php');

define('ACARS_CLIENT_MAX_LENGTH', 20);
define('ACARS_FLIGHT_NUMBER_MAX_LENGTH', 11);
define('PAUSED_PHASE_DETAIL', 'Paused');
define('DIVERTED_PHASE_DETAIL', 'Diverted');

// smartCARS 3's phases, and the generic names smartCARS 4 sends in place of boarding, taxi, taxi_to_gate and deboarding.
$phaseDetails = array(
    'boarding' => 'Boarding',
    'pre_flight' => 'Boarding',
    'push_back' => 'Push back',
    'taxi' => 'Taxi',
    'taxi_out' => 'Taxi',
    'take_off' => 'Take off',
    'rejected_take_off' => 'Rejected take off',
    'climb_out' => 'Climb out',
    'climb' => 'Climb',
    'cruise' => 'Cruise',
    'descent' => 'Descent',
    'approach' => 'Approach',
    'final' => 'Final',
    'landed' => 'Landed',
    'go_around' => 'Go around',
    'taxi_to_gate' => 'Taxi to gate',
    'taxi_in' => 'Taxi to gate',
    'deboarding' => 'Deboarding',
    'complete' => 'Deboarding',
    'diverted' => DIVERTED_PHASE_DETAIL,
);

// A diverted flight shows Diverted only in the air, as phpVMS 7 does; Paused and the ground phases keep their text.
$airbornePhaseDetails = array('Take off', 'Climb out', 'Climb', 'Cruise', 'Descent', 'Approach', 'Final', 'Go around');

$database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE timestamp < DATE_SUB(NOW(), INTERVAL 18 HOUR)');

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}
assertData($_POST, array('timeRemaining' => 'float', 'latitude' => 'latitude', 'longitude' => 'longitude', 'heading' => 'heading', 'altitude' => 'integer', 'groundSpeed' => 'integer', 'distanceRemaining' => 'integer', 'route' => 'array', 'network' => 'network'));
if ($_POST['distanceRemaining'] < 0) {
    refuse(400, 'Distance remaining must be above 0', 'invalid_request');
}
if ($_POST['groundSpeed'] < 0) {
    refuse(400, 'Ground speed must be above 0', 'invalid_request');
}

$flight = requestedFlight($database, $pilotID, $_POST);
if ($flight['row'] === null && $flight['bidID'] === null) {
    refuseUnnamedFlight($flight);
}
$row = $flight['row'];
$isFreeFlight = $row !== null && $row['kind'] === 'free';
if (!$isFreeFlight || isset($_POST['aircraft'])) {
    assertData($_POST, array('aircraft' => 'integer'));
}
if ($row !== null && $row['state'] !== 'open') {
    exit;
}
$bidID = $flight['bidID'];

if ($isFreeFlight) {
    $numbering = charterFlightNumber($database, $row['flightnum'], true);
    $flightDetails = array(
        'code' => $numbering === null ? '' : strtoupper($numbering['code']),
        'flightnum' => $numbering === null ? $row['flightnum'] : strtoupper($numbering['flightnum']),
        'depicao' => $row['depicao'],
        'arricao' => $row['arricao'],
        'deptime' => '',
        'arrtime' => '',
    );
    $aircraft = isset($_POST['aircraft']) ? $_POST['aircraft'] : $row['aircraftID'];
} else {
    $flightDetails = $database->fetch('SELECT ' . dbPrefix . 'schedules.code, ' . dbPrefix . 'schedules.flightnum, ' . dbPrefix . 'schedules.aircraft, ' . dbPrefix . 'schedules.depicao, ' . dbPrefix . 'schedules.arricao, ' . dbPrefix . 'schedules.deptime, ' . dbPrefix . 'schedules.arrtime FROM ' . dbPrefix . 'schedules INNER JOIN ' . dbPrefix . 'bids ON ' . dbPrefix . 'bids.pilotid = ? AND ' . dbPrefix . 'bids.bidid = ? WHERE ' . dbPrefix . 'schedules.id = ' . dbPrefix . 'bids.routeid', array($pilotID, $bidID));
    if ($flightDetails === null) {
        error(500, 'The flight could not be checked');
    }
    if ($flightDetails === array()) {
        if (filedPirepId($database, $pilotID, $bidID) !== null) {
            exit;
        }
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    }
    $flightDetails = $flightDetails[0];
    $aircraft = $_POST['aircraft'];
}

$phase = isset($_POST['phase']) && is_string($_POST['phase']) ? strtolower(trim($_POST['phase'])) : '';
if (isset($_POST['paused']) && $_POST['paused'] === true) {
    $phaseDetail = PAUSED_PHASE_DETAIL;
} elseif (isset($phaseDetails[$phase])) {
    $phaseDetail = $phaseDetails[$phase];
} else {
    // An empty, missing or unknown phase keeps the last one; phpVMS keeps one row per pilot, so only this flight's counts.
    $phaseDetail = '';
    $lastPhase = $isFreeFlight
        ? $database->fetch('SELECT a.phasedetail FROM ' . dbPrefix . 'acarsdata a WHERE a.pilotid = ? AND EXISTS (SELECT 1 FROM smartCARS3_OngoingFlights o WHERE o.pilotID = ? AND o.uuid = ?)', array($pilotID, $pilotID, $row['uuid']))
        : $database->fetch('SELECT a.phasedetail FROM ' . dbPrefix . 'acarsdata a WHERE a.pilotid = ? AND EXISTS (SELECT 1 FROM smartCARS3_OngoingFlights o WHERE o.pilotID = ? AND o.bidID = ?)', array($pilotID, $pilotID, $bidID));
    if ($lastPhase === null) {
        error(500, 'The flight could not be checked');
    }
    if ($lastPhase !== array()) {
        $phaseDetail = $lastPhase[0]['phasedetail'];
    }
}

$arrival = $flightDetails['arricao'];
if ($row !== null && $row['diversion'] !== null) {
    $arrival = $row['diversion'];
    if (in_array($phaseDetail, $airbornePhaseDetails, true)) {
        $phaseDetail = DIVERTED_PHASE_DETAIL;
    }
}

require_once('../core/common/NavData.class.php');
require_once('../core/common/ACARSData.class.php');

$flightUpdate = ACARSData::UpdateFlightData($pilotID, array(
    'pilotid' => $pilotID,
    'flightnum' => substr($flightDetails['code'] . $flightDetails['flightnum'], 0, ACARS_FLIGHT_NUMBER_MAX_LENGTH),
    'aircraft' => $aircraft,
    'lat' => $_POST['latitude'],
    'lng' => $_POST['longitude'],
    'heading' => $_POST['heading'],
    'alt' => $_POST['altitude'],
    'gs' => $_POST['groundSpeed'],
    'depicao' => $flightDetails['depicao'],
    'arricao' => $arrival,
    'deptime' => $flightDetails['deptime'],
    'arrtime' => $flightDetails['arrtime'],
    'route' => implode(' ', $_POST['route']),
    'distremain' => intval(round(nmToVaDistance($_POST['distanceRemaining']))),
    'timeremaining' => sprintf('%01d:%02d', floor($_POST['timeRemaining']), round($_POST['timeRemaining'] * 60) % 60),
    'phasedetail' => $phaseDetail,
    'online' => $_POST['network'],
    'client' => clientName(isset($_SERVER['HTTP_USER_AGENT']) ? $_SERVER['HTTP_USER_AGENT'] : null, ACARS_CLIENT_MAX_LENGTH)
));

if ($flightUpdate === false) {
    error(500, 'Failed updating flight data');
}

$database->execute('INSERT INTO smartCARS3_OngoingFlights (pilotID, bidID, uuid, heading, latitude, longitude) VALUES (?, ?, ?, ?, ?, ?)', array($pilotID, $bidID === null ? 0 : $bidID, $row === null ? null : $row['uuid'], $_POST['heading'], $_POST['latitude'], $_POST['longitude']));
if ($row !== null) {
    touchFlight($database, $pilotID, $row['uuid']);
}
