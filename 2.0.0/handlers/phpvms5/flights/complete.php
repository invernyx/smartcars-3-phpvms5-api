<?php

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
assertData($_POST, array('bidID' => 'int', 'aircraft' => 'int', 'remainingLoad' => 'int', 'flightTime' => 'double', 'landingRate' => 'int', 'fuelUsed' => 'float', 'route' => 'array', 'flightLog' => 'string', 'flightData' => 'string'));

require_once(__DIR__ . '/../assets/filing.php');
require_once('../core/common/NavData.class.php');
require_once('../core/common/ACARSData.class.php');

$bidID = intval($_POST['bidID']);

$pirepID = withBidLock($database, $bidID, function () use ($database, $pilotID, $bidID) {
    $bids = $database->fetch('SELECT routeid FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
    if ($bids === null)
        error(500, 'The flight could not be checked');
    if ($bids === array()) {
        $filedPirepID = filedPirepId($database, $pilotID, $bidID);
        if ($filedPirepID !== null)
            return $filedPirepID;
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    }
    $route = $database->fetch('SELECT code, flightnum, depicao, arricao, notes FROM ' . dbPrefix . 'schedules WHERE id=?', array($bids[0]['routeid']));
    if ($route === null)
        error(500, 'The flight could not be checked');
    if ($route === array())
        refuse(404, 'There is no ongoing flight', 'no_active_flight');
    $route = $route[0];

    $flightLog = base64_decode($_POST['flightLog'], true);
    if ($flightLog === false)
        refuse(422, 'Invalid flight log', 'invalid_request');
    $flightData = base64_decode($_POST['flightData'], true);
    if ($flightData !== false)
        $flightData = json_decode($flightData, true);
    if (!is_array($flightData) || array_values($flightData) !== $flightData)
        refuse(422, 'Invalid flight data', 'invalid_request');

    $data = array(
        'pilotid' => $pilotID,
        'code' => $route['code'],
        'flightnum' => $route['flightnum'],
        'depicao' => $route['depicao'],
        'arricao' => $route['arricao'],
        'route' => implode(' ', $_POST['route']),
        'aircraft' => $_POST['aircraft'],
        'flighttime' => sprintf('%01d:%02d', floor($_POST['flightTime']), round($_POST['flightTime'] * 60) % 60),
        'landingrate' => round($_POST['landingRate']),
        'submitdate' => date('Y-m-d H:i:s'),
        'fuelused' => $_POST['fuelUsed'],
        'source' => 'smartCARS 3',
        'load' => $_POST['remainingLoad'],
        'log' => implode('*', explode("\n", $flightLog)),
        'comment' => isset($_POST['comments']) && is_string($_POST['comments']) ? $_POST['comments'] : ''
    );

    // FilePIREP removes some bid of the pilot with the same code and flight number, not necessarily this one.
    $otherBids = otherBidsOnFlight($database, $pilotID, $bidID, $route['code'], $route['flightnum']);
    PIREPData::$pirepid = null;
    if (ACARSData::FilePIREP($pilotID, $data) === false)
        error(500, 'Failed submitting PIREP');

    // ACARSData::$pirepid is not used: FilePIREP reads DB::$insert_id after another query has changed it.
    if (PIREPData::$pirepid !== null) {
        $pirepID = intval(PIREPData::$pirepid);
    } else {
        // phpVMS took it for a duplicate of an earlier PIREP (PIREP_CHECK_DUPLICATE) and inserted nothing.
        $earlier = fetchAfterFiling($database, 'SELECT pirepid FROM ' . dbPrefix . 'pireps WHERE pilotid=? AND code=? AND flightnum=? ORDER BY pirepid DESC LIMIT 1', array($pilotID, $route['code'], $route['flightnum']));
        if ($earlier === null || $earlier === array())
            error(500, 'Failed submitting PIREP');
        $pirepID = intval($earlier[0]['pirepid']);
    }
    recordFiledFlight($database, $pilotID, $bidID, $pirepID);
    runModuleStatement($database, 'DELETE FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
    runModuleStatement($database, 'UPDATE ' . dbPrefix . 'schedules SET bidid=0 WHERE id=? AND bidid=?', array($bids[0]['routeid'], $bidID));
    restoreRemovedBids($database, $otherBids, $route['code'], $route['flightnum'], $pirepID);

    $locationData = fetchAfterFiling($database, 'SELECT heading, latitude, longitude FROM smartCARS3_OngoingFlights WHERE pilotID=? AND bidID=? ORDER BY timestamp DESC', array($pilotID, $bidID));
    if ($locationData === null) {
        error_log('smartCARS: the locations of bid ' . $bidID . ' could not be read');
        $locationData = array();
    }

    runModuleStatement($database, 'DELETE FROM smartCARS3_BidAircraft WHERE bidid=?', array($bidID));

    if ($route['notes'] === 'smartCARS Charter Flight')
        runModuleStatement($database, 'DELETE FROM ' . dbPrefix . 'schedules WHERE id=?', array($bids[0]['routeid']));

    runModuleStatement($database, 'INSERT INTO smartCARS3_FlightData (pilotID, pirepID, locations, log) VALUES (?, ?, ?, ?)', array($pilotID, $pirepID, gzencode(json_encode($locationData)), gzencode(json_encode($flightData))));
    runModuleStatement($database, 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID=? AND bidID=?', array($pilotID, $bidID));
    return $pirepID;
});

echo (json_encode(array('pirepID' => $pirepID)));
