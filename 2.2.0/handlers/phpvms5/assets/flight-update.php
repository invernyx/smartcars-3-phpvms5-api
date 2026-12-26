<?php
require_once(__DIR__ . '/charter.php');
require_once(__DIR__ . '/client.php');
require_once(__DIR__ . '/units.php');
require_once(__DIR__ . '/flights.php');

define('ACARS_CLIENT_MAX_LENGTH', 20);
define('ACARS_FLIGHT_NUMBER_MAX_LENGTH', 11);
define('PAUSED_PHASE_DETAIL', 'Paused');
define('DIVERTED_PHASE_DETAIL', 'Diverted');

// smartCARS 3's phases, and the generic names smartCARS 4 sends in place of boarding, taxi, taxi_to_gate and deboarding.
define('PHASE_DETAILS', array(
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
));

// A diverted flight shows Diverted only in the air, as phpVMS 7 does; Paused and the ground phases keep their text.
define('AIRBORNE_PHASE_DETAILS', array('Take off', 'Climb out', 'Climb', 'Cruise', 'Descent', 'Approach', 'Final', 'Go around'));

function flightUpdateAnswer($status, $message = null, $code = null)
{
    if ($message === null)
        return array('status' => $status, 'body' => array());
    if ($code === null)
        return array('status' => $status, 'body' => array('message' => $message));
    return array('status' => $status, 'body' => array('message' => $message, 'code' => $code));
}

function applyFlightUpdate($database, $pilotID, array $input)
{
    return catchRouteAnswer(function () use ($database, $pilotID, $input) {
        return flightUpdateSteps($database, $pilotID, $input);
    });
}

function flightUpdateSteps(Database $database, $pilotID, array $input)
{
    $database->execute('DELETE FROM smartCARS3_OngoingFlights WHERE timestamp < DATE_SUB(NOW(), INTERVAL 18 HOUR)');

    assertData($input, array('timeRemaining' => 'float', 'latitude' => 'latitude', 'longitude' => 'longitude', 'heading' => 'heading', 'altitude' => 'integer', 'groundSpeed' => 'integer', 'distanceRemaining' => 'integer', 'route' => 'array', 'network' => 'network'));
    if ($input['distanceRemaining'] < 0)
        return flightUpdateAnswer(400, 'Distance remaining must be above 0', 'invalid_request');
    if ($input['groundSpeed'] < 0)
        return flightUpdateAnswer(400, 'Ground speed must be above 0', 'invalid_request');

    $flight = requestedFlight($database, $pilotID, $input);
    if ($flight['row'] === null && $flight['bidID'] === null)
        refuseUnnamedFlight($flight);
    $row = $flight['row'];
    $isFreeFlight = $row !== null && $row['kind'] === 'free';
    if (!$isFreeFlight || isset($input['aircraft']))
        assertData($input, array('aircraft' => 'integer'));
    if ($row !== null && $row['state'] !== 'open')
        return flightUpdateAnswer(200);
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
        $aircraft = isset($input['aircraft']) ? $input['aircraft'] : $row['aircraftID'];
    } else {
        $flightDetails = $database->fetch('SELECT ' . dbPrefix . 'schedules.code, ' . dbPrefix . 'schedules.flightnum, ' . dbPrefix . 'schedules.aircraft, ' . dbPrefix . 'schedules.depicao, ' . dbPrefix . 'schedules.arricao, ' . dbPrefix . 'schedules.deptime, ' . dbPrefix . 'schedules.arrtime FROM ' . dbPrefix . 'schedules INNER JOIN ' . dbPrefix . 'bids ON ' . dbPrefix . 'bids.pilotid = ? AND ' . dbPrefix . 'bids.bidid = ? WHERE ' . dbPrefix . 'schedules.id = ' . dbPrefix . 'bids.routeid', array($pilotID, $bidID));
        if ($flightDetails === null)
            return flightUpdateAnswer(500, 'The flight could not be checked');
        if ($flightDetails === array()) {
            if (filedPirepId($database, $pilotID, $bidID) !== null)
                return flightUpdateAnswer(200);
            return flightUpdateAnswer(404, 'There is no ongoing flight', 'no_active_flight');
        }
        $flightDetails = $flightDetails[0];
        $aircraft = $input['aircraft'];
    }

    $phaseDetails = PHASE_DETAILS;
    $phase = isset($input['phase']) && is_string($input['phase']) ? strtolower(trim($input['phase'])) : '';
    if (isset($input['paused']) && $input['paused'] === true) {
        $phaseDetail = PAUSED_PHASE_DETAIL;
    } elseif (isset($phaseDetails[$phase])) {
        $phaseDetail = $phaseDetails[$phase];
    } else {
        // An empty, missing or unknown phase keeps the last one; phpVMS keeps one row per pilot, so only this flight's counts.
        $phaseDetail = '';
        $lastPhase = $isFreeFlight
            ? $database->fetch('SELECT a.phasedetail FROM ' . dbPrefix . 'acarsdata a WHERE a.pilotid = ? AND EXISTS (SELECT 1 FROM smartCARS3_OngoingFlights o WHERE o.pilotID = ? AND o.uuid = ?)', array($pilotID, $pilotID, $row['uuid']))
            : $database->fetch('SELECT a.phasedetail FROM ' . dbPrefix . 'acarsdata a WHERE a.pilotid = ? AND EXISTS (SELECT 1 FROM smartCARS3_OngoingFlights o WHERE o.pilotID = ? AND o.bidID = ?)', array($pilotID, $pilotID, $bidID));
        if ($lastPhase === null)
            return flightUpdateAnswer(500, 'The flight could not be checked');
        if ($lastPhase !== array())
            $phaseDetail = $lastPhase[0]['phasedetail'];
    }

    $arrival = $flightDetails['arricao'];
    if ($row !== null && $row['diversion'] !== null) {
        $arrival = $row['diversion'];
        if (in_array($phaseDetail, AIRBORNE_PHASE_DETAILS, true))
            $phaseDetail = DIVERTED_PHASE_DETAIL;
    }

    require_once('../core/common/NavData.class.php');
    require_once('../core/common/ACARSData.class.php');

    $flightUpdate = ACARSData::UpdateFlightData($pilotID, array(
        'pilotid' => $pilotID,
        'flightnum' => substr($flightDetails['code'] . $flightDetails['flightnum'], 0, ACARS_FLIGHT_NUMBER_MAX_LENGTH),
        'aircraft' => $aircraft,
        'lat' => $input['latitude'],
        'lng' => $input['longitude'],
        'heading' => $input['heading'],
        'alt' => $input['altitude'],
        'gs' => $input['groundSpeed'],
        'depicao' => $flightDetails['depicao'],
        'arricao' => $arrival,
        'deptime' => $flightDetails['deptime'],
        'arrtime' => $flightDetails['arrtime'],
        'route' => implode(' ', $input['route']),
        'distremain' => intval(round(nmToVaDistance($input['distanceRemaining']))),
        'timeremaining' => sprintf('%01d:%02d', floor($input['timeRemaining']), round($input['timeRemaining'] * 60) % 60),
        'phasedetail' => $phaseDetail,
        'online' => $input['network'],
        'client' => clientName(isset($_SERVER['HTTP_USER_AGENT']) ? $_SERVER['HTTP_USER_AGENT'] : null, ACARS_CLIENT_MAX_LENGTH)
    ));

    if ($flightUpdate === false)
        return flightUpdateAnswer(500, 'Failed updating flight data');

    $database->execute('INSERT INTO smartCARS3_OngoingFlights (pilotID, bidID, uuid, heading, latitude, longitude) VALUES (?, ?, ?, ?, ?, ?)', array($pilotID, $bidID === null ? 0 : $bidID, $row === null ? null : $row['uuid'], $input['heading'], $input['latitude'], $input['longitude']));
    if ($row !== null)
        touchFlight($database, $pilotID, $row['uuid']);
    return flightUpdateAnswer(200);
}
