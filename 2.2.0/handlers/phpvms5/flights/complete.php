<?php

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
assertData($_POST, array('remainingLoad' => 'int', 'flightTime' => 'double', 'landingRate' => 'int', 'fuelUsed' => 'float', 'route' => 'array', 'flightLog' => 'string', 'flightData' => 'string'));
if ($_POST['flightTime'] < 0)
    refuse(400, 'The flight time cannot be negative', 'invalid_request');

require_once(__DIR__ . '/../assets/charter.php');
require_once(__DIR__ . '/../assets/config.php');
require_once(__DIR__ . '/../assets/filing.php');
require_once(__DIR__ . '/../assets/flights.php');
require_once(__DIR__ . '/../assets/placeholders.php');
require_once('../core/common/NavData.class.php');
require_once('../core/common/ACARSData.class.php');

define('PIREP_SOURCE_MAX_LENGTH', 25);
define('FREE_FLIGHT_TYPE', 'H');
define('FREE_FLIGHT_SCHEDULE_NOTES', 'smartCARS Free Flight');
define('SCHEDULE_FLIGHT_LEVEL_MAX_LENGTH', 6);
define('PIREP_UNCONFIRMED_MESSAGE', 'The PIREP may have been filed, check the PIREPs before filing again');

function decodedFiling(array $input)
{
    $flightLog = base64_decode($input['flightLog'], true);
    if ($flightLog === false)
        refuse(422, 'Invalid flight log', 'invalid_request');
    $flightData = base64_decode($input['flightData'], true);
    if ($flightData !== false)
        $flightData = json_decode($flightData, true);
    if (!is_array($flightData) || array_values($flightData) !== $flightData)
        refuse(422, 'Invalid flight data', 'invalid_request');
    return array($flightLog, $flightData);
}

function filedPirepData($pilotID, array $input, $flightLog, $flightType, $userAgent, $route)
{
    $totalMinutes = (int) round($input['flightTime'] * 60);
    return array(
        'pilotid' => $pilotID,
        'route' => $route,
        'flighttime' => sprintf('%d:%02d', intdiv($totalMinutes, 60), $totalMinutes % 60),
        'landingrate' => round($input['landingRate']),
        'submitdate' => date('Y-m-d H:i:s'),
        'fuelused' => $input['fuelUsed'],
        'source' => clientName($userAgent, PIREP_SOURCE_MAX_LENGTH),
        'load' => filedLoad($input, $flightType, $userAgent),
        'distance' => filedDistance($input),
        'log' => implode('*', explode("\n", $flightLog)),
        'comment' => isset($input['comments']) && is_string($input['comments']) ? $input['comments'] : ''
    );
}

function storeFlightData(Database $database, $pilotID, $pirepID, array $locationData, array $flightData)
{
    if (runModuleStatement($database, 'INSERT INTO smartCARS3_FlightData (pilotID, pirepID, locations, log) VALUES (?, ?, ?, ?)', array($pilotID, $pirepID, gzencode(json_encode($locationData)), gzencode(json_encode($flightData)))))
        return true;
    error_log('smartCARS: the flight data of PIREP ' . intval($pirepID) . ' could not be stored, its positions are kept');
    return false;
}

// A duplicate keeps the earlier PIREP's data. Positions that could not be read (null) stay for a manual repair,
// but the flight log, which only this request holds, is stored anyway.
function arePositionsStored(Database $database, $pilotID, $pirepID, $isNewPirep, $locationData, array $flightData)
{
    if (!$isNewPirep)
        return true;
    $isStored = storeFlightData($database, $pilotID, $pirepID, $locationData === null ? array() : $locationData, $flightData);
    return $isStored && $locationData !== null;
}

// Answers null when the PIREP could not be read.
function isFiledPirep(Database $database, $pirepId, $pilotID, array $data, $lastPirepId)
{
    if ($pirepId <= $lastPirepId)
        return false;
    $rows = fetchAfterFiling($database, 'SELECT pilotid, code, flightnum, depicao, arricao FROM ' . dbPrefix . 'pireps WHERE pirepid = ?', array($pirepId));
    if ($rows === null)
        return null;
    if ($rows === array())
        return false;
    $pirep = $rows[0];
    return intval($pirep['pilotid']) === intval($pilotID)
        && strtoupper($pirep['code']) === strtoupper($data['code'])
        && strtoupper($pirep['flightnum']) === strtoupper($data['flightnum'])
        && strtoupper($pirep['depicao']) === strtoupper($data['depicao'])
        && strtoupper($pirep['arricao']) === strtoupper($data['arricao']);
}

// Answers array(pirepID, isNewPirep), or null when nothing of this filing got in. $recordAttempt leaves the flight
// unconfirmed with the last PIREP id before the filing; it stays so whenever the outcome cannot be checked.
function filePirep(Database $database, $pilotID, array $data, callable $recordAttempt, callable $reopenAttempt)
{
    $lastPirep = fetchAfterFiling($database, 'SELECT MAX(pirepid) AS pirepid FROM ' . dbPrefix . 'pireps', array());
    // Without it, an unconfirmed filing could not tell its PIREP from an earlier one of the same flight.
    if ($lastPirep === null)
        error(500, 'The flight could not be checked');
    $lastPirepId = $lastPirep === array() || $lastPirep[0]['pirepid'] === null ? 0 : intval($lastPirep[0]['pirepid']);
    if (!capUnconfirmedFilings($database, $pilotID, $lastPirepId))
        error(500, 'The flight could not be checked');
    $filing = intval($pilotID) . ' (' . $data['code'] . $data['flightnum'] . ')';
    if (!$recordAttempt($lastPirepId)) {
        error_log('smartCARS: the filing of pilot ' . $filing . ' could not be recorded, it is not filed');
        error(500, 'Failed submitting PIREP');
    }
    PIREPData::$pirepid = null;
    if (ACARSData::FilePIREP($pilotID, $data) === false)
        return null;

    // ACARSData::$pirepid is not used: FilePIREP reads DB::$insert_id after another query has changed it.
    if (PIREPData::$pirepid !== null) {
        $pirepId = intval(PIREPData::$pirepid);
        // phpVMS ignores its INSERT's failure and answers the connection's previous insert id, which may be another table's or another pilot's PIREP.
        $isFiled = isFiledPirep($database, $pirepId, $pilotID, $data, $lastPirepId);
        if ($isFiled === null) {
            // The PIREP may be in: giving the bid back would let a retry file it twice, so nothing is given back; a retry
            // looks for the PIREP among those above $lastPirepId instead of filing again.
            error_log('smartCARS: phpVMS answered PIREP ' . $pirepId . ' for a filing of pilot ' . $filing . ' but it could not be checked, the flight is left unconfirmed');
            refuse(500, PIREP_UNCONFIRMED_MESSAGE, 'pirep_unconfirmed');
        }
        if (!$isFiled) {
            error_log('smartCARS: phpVMS answered PIREP ' . $pirepId . ' for a filing of pilot ' . $filing . ' that it did not insert');
            return null;
        }
        return array($pirepId, true);
    }
    // phpVMS took it for a duplicate of an earlier PIREP (PIREP_CHECK_DUPLICATE) and inserted nothing.
    $earlier = fetchAfterFiling($database, 'SELECT pirepid FROM ' . dbPrefix . 'pireps WHERE pilotid=? AND code=? AND flightnum=? ORDER BY pirepid DESC LIMIT 1', array($pilotID, $data['code'], $data['flightnum']));
    if ($earlier === null) {
        // Nothing was inserted, so the flight is not left unconfirmed: a retry past phpVMS's duplicate window would
        // file it a second time. The plain 500 makes the client look for the earlier PIREP itself.
        error_log('smartCARS: phpVMS took a filing of pilot ' . $filing . ' for a duplicate but the earlier PIREP could not be read');
        $reopenAttempt();
        error(500, 'Failed submitting PIREP');
    }
    if ($earlier === array())
        return null;
    // A duplicate answers the earlier PIREP, which keeps the values and flight data it was filed with.
    return array(intval($earlier[0]['pirepid']), false);
}

// Any PIREP the unconfirmed filing inserted has an id above the one kept with the flight, and no higher than the last
// one read before the pilot's next filing, as the pilot's filings run one at a time; it is matched on what was filed.
function recoveredFiling(Database $database, $pilotID, array $row)
{
    $cap = $row['filingBeforePirepID'] === null ? null : intval($row['filingBeforePirepID']);
    $rows = fetchAfterFiling(
        $database,
        'SELECT p.pirepid FROM ' . dbPrefix . 'pireps p WHERE p.pirepid > ? AND (? IS NULL OR p.pirepid <= ?) AND p.pilotid = ? AND UPPER(p.code) = ? AND UPPER(p.flightnum) = ? AND UPPER(p.depicao) = ? AND UPPER(p.arricao) = ?'
            . ' AND NOT EXISTS (SELECT 1 FROM smartCARS3_PirepData d WHERE d.pirepID = p.pirepid AND NOT (d.trackingID <=> ?))'
            . ' AND NOT EXISTS (SELECT 1 FROM smartCARS3_FiledFlights f WHERE f.pirepID = p.pirepid AND NOT (f.pilotID = ? AND f.bidID <=> ?))'
            . ' AND NOT EXISTS (SELECT 1 FROM smartCARS3_Flights x WHERE x.pirepID = p.pirepid AND x.uuid <> ?)'
            . ' ORDER BY p.pirepid ASC LIMIT 1',
        array(intval($row['filingAfterPirepID']), $cap, $cap, intval($pilotID), $row['filingCode'], $row['filingFlightnum'], $row['filingDepicao'], $row['filingArricao'], $row['uuid'], intval($pilotID), $row['bidID'] === null ? null : intval($row['bidID']), $row['uuid'])
    );
    if ($rows === null) {
        error_log('smartCARS: the PIREPs of the unconfirmed flight ' . $row['uuid'] . ' could not be checked, it is not filed again');
        refuse(500, PIREP_UNCONFIRMED_MESSAGE, 'pirep_unconfirmed');
    }
    if ($rows === array()) {
        error_log('smartCARS: no PIREP of the unconfirmed flight ' . $row['uuid'] . ' was filed, it is filed again');
        return null;
    }
    $pirepId = intval($rows[0]['pirepid']);
    error_log('smartCARS: the unconfirmed flight ' . $row['uuid'] . ' was filed as PIREP ' . $pirepId);
    return array($pirepId, true);
}

// phpVMS removes one bid per filing, the flight's own while it has it: a stored bid gone since is put back only when it
// is the one bid gone, even if the pilot removed it meanwhile; with two or more gone, none is put back.
function recoveredRemovedBids(Database $database, array $stored, $isOwnBidKept)
{
    if (!$isOwnBidKept)
        return array();
    $gone = array();
    foreach ($stored as $bid) {
        $remaining = fetchAfterFiling($database, 'SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid = ?', array($bid['bidid']));
        if ($remaining === null)
            return array();
        if ($remaining === array())
            $gone[] = $bid;
    }
    if (count($gone) <= 1)
        return $gone;
    error_log('smartCARS: ' . count($gone) . ' bids of the pilot on the flight number are gone since the unconfirmed filing, none is put back');
    return array();
}

function scheduleRows(Database $database, $routeId)
{
    return $database->fetch('SELECT code, flightnum, depicao, arricao, aircraft, flighttype, notes FROM ' . dbPrefix . 'schedules WHERE id=?', array($routeId));
}

function recoveredFlight(array $row)
{
    return array('code' => $row['filingCode'], 'flightnum' => $row['filingFlightnum'], 'arricao' => $row['filingArricao'], 'plannedArrival' => $row['filingPlannedArrival']);
}

function completeBookedFlight(Database $database, array $pilot, $pilotID, array $flight, array $input, $userAgent)
{
    assertData($input, array('aircraft' => 'int'));
    $bidID = $flight['bidID'];
    return withPilotFlightsLock($database, $pilotID, $flight, function () use ($database, $pilot, $pilotID, $flight, $input, $bidID, $userAgent) {
        $namedRow = lockedRequestedRow($database, $pilotID, $flight);
        $row = bookingFlightRow($database, $pilotID, $bidID, $namedRow);
        if ($row !== null && $row['state'] === 'filed' && $row['pirepID'] !== null)
            return intval($row['pirepID']);
        $isUnconfirmed = $row !== null && $row['state'] === 'unconfirmed';
        if ($row !== null && $row['state'] !== 'open' && !$isUnconfirmed)
            refuse(409, 'This flight is not in progress', 'flight_not_in_progress');

        $bids = $database->fetch('SELECT bidid, pilotid, routeid, dateadded FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
        if ($bids === null)
            error(500, 'The flight could not be checked');
        if ($bids === array()) {
            $filedPirepID = filedPirepId($database, $pilotID, $bidID);
            if ($filedPirepID !== null) {
                markBidFlights($database, $pilotID, $bidID, 'filed', $filedPirepID);
                return $filedPirepID;
            }
            if (!$isUnconfirmed)
                refuse(404, 'There is no ongoing flight', 'no_active_flight');
        }
        $isOwnBidKept = $bids !== array();

        list($flightLog, $flightData) = decodedFiling($input);
        $filedValues = filedFlightValues($input);

        // The kept values are all a recovery needs: a schedule removed since does not hide the PIREP.
        $filed = $isUnconfirmed ? recoveredFiling($database, $pilotID, $row) : null;
        if ($filed !== null) {
            $routeId = intval($row['filingRouteID']);
            $route = scheduleRows($database, $routeId);
            $route = $route === null || $route === array() ? null : $route[0];
            $filing = recoveredFlight($row);
            $otherBids = recoveredRemovedBids($database, storedRemovedBids($row), $isOwnBidKept);
            $trackingId = $row['uuid'];
        } else {
            $removedBids = $isUnconfirmed ? recoveredRemovedBids($database, storedRemovedBids($row), $isOwnBidKept) : array();
            // Nothing of the booking's unconfirmed flight got in: the flight the call named is filed, with its own
            // diversion and tracking id.
            $fileRow = $row;
            $settledUuid = null;
            if ($isUnconfirmed && $namedRow !== null && $namedRow['uuid'] !== $row['uuid']) {
                $settledUuid = $row['uuid'];
                $fileRow = $namedRow;
            }
            $routeId = $isOwnBidKept ? intval($bids[0]['routeid']) : intval($row['filingRouteID']);
            $route = scheduleRows($database, $routeId);
            if ($route === null)
                error(500, 'The flight could not be checked');
            if ($route === array())
                refuse(404, 'There is no ongoing flight', 'no_active_flight');
            $route = $route[0];
            $filing = array_merge(filedPirepData($pilotID, $input, $flightLog, $route['flighttype'], $userAgent, coreSafeRoute($input['route'], 'bid ' . intval($bidID))), array(
                'code' => $route['code'],
                'flightnum' => $route['flightnum'],
                'depicao' => $route['depicao'],
                'arricao' => filedArrival($database, $fileRow, $route['arricao']),
                'aircraft' => filedAircraftId($database, $bidID, $input['aircraft'], $route['aircraft'], $pilot['ranklevel']),
                'plannedArrival' => strtoupper($route['arricao']),
            ));
            // FilePIREP removes some bid of the pilot with the same code and flight number, not necessarily this one;
            // an unconfirmed filing whose PIREP did not get in may have removed one already.
            $otherBids = mergedBids($removedBids, otherBidsOnFlight($database, $pilotID, $bidID, $route['code'], $route['flightnum']));
            $attemptUuid = $fileRow === null ? null : $fileRow['uuid'];
            // A row made here for a call by bid alone has an id no client knows, which signed analyses could not match.
            $trackingId = $attemptUuid;
            $data = $filing;
            unset($data['plannedArrival']);
            $reopenAttempt = function () use ($database, $pilotID, &$attemptUuid) {
                if (is_string($attemptUuid))
                    reopenFlight($database, $pilotID, $attemptUuid);
            };
            $filed = filePirep($database, $pilotID, $data, function ($afterPirepId) use ($database, $pilotID, $bidID, $routeId, $filing, $otherBids, $settledUuid, &$attemptUuid) {
                if ($attemptUuid === null)
                    $attemptUuid = createFlight($database, array('pilotID' => $pilotID, 'bidID' => $bidID, 'kind' => 'booked'));
                $isRecorded = $attemptUuid !== false && recordFilingAttempt($database, $pilotID, $attemptUuid, $afterPirepId, $routeId, $filing, $filing['plannedArrival'], $otherBids);
                // The unconfirmed flight keeps the bids it removed until this filing holds them.
                if ($isRecorded && $settledUuid !== null)
                    reopenFlight($database, $pilotID, $settledUuid);
                return $isRecorded;
            }, $reopenAttempt);
            if ($filed === null) {
                $reopenAttempt();
                // Nothing was filed, so the flight's own bid comes back whatever was filed on its number since it was booked.
                if ($bids !== array()) {
                    $ownBid = $bids[0];
                    runModuleStatement($database, 'INSERT IGNORE INTO ' . dbPrefix . 'bids (bidid, pilotid, routeid, dateadded) VALUES (?, ?, ?, ?)', array($ownBid['bidid'], $ownBid['pilotid'], $ownBid['routeid'], $ownBid['dateadded']));
                    runModuleStatement($database, 'UPDATE ' . dbPrefix . 'schedules SET bidid = ? WHERE id = ? AND bidid = 0', array($ownBid['bidid'], $ownBid['routeid']));
                }
                restoreRemovedBids($database, $otherBids, $route['code'], $route['flightnum'], 0);
                error(500, 'Failed submitting PIREP');
            }
        }
        list($pirepID, $isNewPirep) = $filed;
        recordFiledFlight($database, $pilotID, $bidID, $pirepID);
        markBidFlights($database, $pilotID, $bidID, 'filed', $pirepID);
        $plannedArrival = strtoupper($filing['plannedArrival']);
        $isDiverted = strtoupper($filing['arricao']) !== $plannedArrival;
        if ($isNewPirep) {
            recordFiledFlightValues($database, $pilotID, $pirepID, $filedValues, $trackingId, $isDiverted ? $plannedArrival : null);
            if ($isDiverted)
                recordDiversionComment($database, $pilotID, $pirepID, $plannedArrival, strtoupper($filing['arricao']));
        }
        runModuleStatement($database, 'DELETE FROM ' . dbPrefix . 'bids WHERE bidid=? AND pilotid=?', array($bidID, $pilotID));
        runModuleStatement($database, 'UPDATE ' . dbPrefix . 'schedules SET bidid=0 WHERE id=? AND bidid=?', array($routeId, $bidID));
        restoreRemovedBids($database, $otherBids, $filing['code'], $filing['flightnum'], $pirepID);

        // A flight named by its uuid owns its positions; a bid id can be handed out again and still hold another
        // flight's kept ones. smartCARS 3 sends no uuid, so its positions stay found by bid. An unknown uuid's updates
        // were stored without one, so it takes only the booking's positions no flight owns.
        $positionsUuid = $flight['isUuidSent'] && $namedRow !== null ? $namedRow['uuid'] : null;
        $unownedOnlySql = $flight['isUuidSent'] && $namedRow === null ? ' AND uuid IS NULL' : '';
        $locationData = $positionsUuid === null
            ? fetchAfterFiling($database, 'SELECT heading, latitude, longitude FROM smartCARS3_OngoingFlights WHERE pilotID=? AND bidID=?' . $unownedOnlySql . ' ORDER BY timestamp DESC, id DESC', array($pilotID, $bidID))
            : fetchAfterFiling($database, 'SELECT heading, latitude, longitude FROM smartCARS3_OngoingFlights WHERE pilotID=? AND uuid=? ORDER BY timestamp DESC, id DESC', array($pilotID, $positionsUuid));
        if ($locationData === null && $isNewPirep)
            error_log('smartCARS: the locations of ' . ($positionsUuid === null ? 'bid ' . $bidID : 'flight ' . $positionsUuid) . ' could not be read, its positions are kept');

        runModuleStatement($database, 'DELETE FROM smartCARS3_BidAircraft WHERE bidid=?', array($bidID));

        if ($route !== null && $route['notes'] === CHARTER_FLIGHT_NOTES)
            runModuleStatement($database, 'DELETE FROM ' . dbPrefix . 'schedules WHERE id=?', array($routeId));

        if (arePositionsStored($database, $pilotID, $pirepID, $isNewPirep, $locationData, $flightData)) {
            if ($positionsUuid === null)
                runModuleStatement($database, 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID=? AND bidID=?' . $unownedOnlySql, array($pilotID, $bidID));
            else
                runModuleStatement($database, 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID=? AND uuid=?', array($pilotID, $positionsUuid));
        }
        return $pirepID;
    });
}

function freeFlightRowAirport(Database $database, array $row, $column)
{
    $icao = freeFlightAirport($database, $row[$column]);
    if ($icao !== null)
        return $icao;
    // phpVMS 5 asks an outside service for an airport it does not know, from inside the filing.
    error_log('smartCARS: flight ' . $row['uuid'] . ' files ' . FREE_FLIGHT_AIRPORT . ' in place of ' . $row[$column] . ', which is no longer known');
    return FREE_FLIGHT_AIRPORT;
}

function freeFlightFiledNumber(array $row, array $input)
{
    $sent = inputValue($input, 'flightNumber');
    if ($sent === null)
        return $row['flightnum'];
    $number = is_string($sent) ? cleanFreeFlightNumber($sent) : '';
    if ($number === '') {
        error_log('smartCARS: flight ' . $row['uuid'] . ' keeps its flight number, the filed one holds no letter, digit or hyphen');
        return $row['flightnum'];
    }
    return $number;
}

function filedFreeAircraftId(Database $database, array $row, array $input, $pilotRankLevel, $placeholderAircraftId)
{
    $aircraftId = $row['aircraftID'] === null ? intval($placeholderAircraftId) : intval($row['aircraftID']);
    $sent = inputValue($input, 'aircraft');
    if (!is_numeric($sent) || intval($sent) === $aircraftId)
        return $aircraftId;
    $refusal = aircraftRefusal($database, intval($sent), $pilotRankLevel);
    if ($refusal === null)
        return intval($sent);
    error_log('smartCARS: flight ' . $row['uuid'] . ' keeps aircraft ' . $aircraftId . ' instead of ' . intval($sent) . ': ' . $refusal['reason']);
    return $aircraftId;
}

function freeFlightDistance(Database $database, $departure, $arrival)
{
    $airports = fetchBidRows($database, 'SELECT icao, lat, lng FROM ' . dbPrefix . 'airports WHERE icao IN (?, ?)', array($departure, $arrival));
    $positions = array();
    foreach ($airports as $airport)
        $positions[strtoupper($airport['icao'])] = $airport;
    if (!isset($positions[$departure]) || !isset($positions[$arrival]))
        return 0;
    return nmToVaDistance(coordinatesToNM($positions[$departure]['lat'], $positions[$departure]['lng'], $positions[$arrival]['lat'], $positions[$arrival]['lng']));
}

function filedScheduleType($code, $flightNumber)
{
    // phpVMS files the type and finances of the first schedule it finds by code and number, which may be a real one rather than the stand-in.
    $schedules = SchedulesData::findSchedules(array('s.code' => strtoupper($code), 's.flightnum' => strtoupper($flightNumber)));
    if (!is_array($schedules) || $schedules === array() || !isset($schedules[0]->flighttype))
        return FREE_FLIGHT_TYPE;
    return $schedules[0]->flighttype;
}

// A free flight's row is its only filing record, so a retry after a failed mark finds the PIREP by its tracking id.
function freeFlightPirepId(Database $database, $pilotID, $uuid, $isUnconfirmed)
{
    $rows = fetchAfterFiling($database, 'SELECT d.pirepID FROM smartCARS3_PirepData d INNER JOIN ' . dbPrefix . 'pireps p ON p.pirepid = d.pirepID WHERE d.pilotID = ? AND d.trackingID = ? AND p.pilotid = ? ORDER BY d.pirepID DESC LIMIT 1', array($pilotID, $uuid, $pilotID));
    if ($rows === null && $isUnconfirmed)
        refuse(500, PIREP_UNCONFIRMED_MESSAGE, 'pirep_unconfirmed');
    if ($rows === null)
        error(500, 'The flight could not be checked');
    return $rows === array() ? null : intval($rows[0]['pirepID']);
}

function markFreeFlightFiled(Database $database, $pilotID, $uuid, $pirepID)
{
    if (!markFlight($database, $pilotID, $uuid, 'filed', $pirepID))
        error_log('smartCARS: flight ' . $uuid . ' was filed as PIREP ' . intval($pirepID) . ' but its row could not be marked filed');
}

function completeFreeFlight(Database $database, array $pilot, $pilotID, array $flight, array $input, $userAgent)
{
    // Called outside the flight lock: it takes its own lock when a placeholder is missing, and GET_LOCK never nests.
    $placeholders = ensureFreeFlightPlaceholders($database, $isPlaceholderLockBusy);
    if ($placeholders === false && $isPlaceholderLockBusy)
        refuse(409, 'This flight is being filed, try again in a moment', 'flight_busy');
    if ($placeholders === false)
        error(500, 'The flight could not be checked');

    return withPilotFlightsLock($database, $pilotID, $flight, function () use ($database, $pilot, $pilotID, $flight, $input, $userAgent, $placeholders) {
        $row = lockedRequestedRow($database, $pilotID, $flight);
        if ($row['state'] === 'filed' && $row['pirepID'] !== null)
            return intval($row['pirepID']);
        $isUnconfirmed = $row['state'] === 'unconfirmed';
        if ($row['state'] !== 'open' && !$isUnconfirmed)
            refuse(409, 'This flight is not in progress', 'flight_not_in_progress');
        $filedPirepId = freeFlightPirepId($database, $pilotID, $row['uuid'], $isUnconfirmed);
        if ($filedPirepId !== null) {
            markFreeFlightFiled($database, $pilotID, $row['uuid'], $filedPirepId);
            return $filedPirepId;
        }

        list($flightLog, $flightData) = decodedFiling($input);
        $filedValues = filedFlightValues($input);

        $filed = $isUnconfirmed ? recoveredFiling($database, $pilotID, $row) : null;
        if ($filed !== null) {
            $filing = recoveredFlight($row);
            $otherBids = recoveredRemovedBids($database, storedRemovedBids($row), true);
        } else {
            $arrivalInput = inputValue($input, 'arrival');
            if ($arrivalInput === null || (is_string($arrivalInput) && trim($arrivalInput) === '')) {
                $plannedArrival = freeFlightRowAirport($database, $row, 'arricao');
            } else {
                $plannedArrival = freeFlightAirport($database, $arrivalInput);
                if ($plannedArrival === null)
                    refuse(422, 'Unknown arrival airport', 'unknown_arrival_airport');
            }
            $numbering = charterFlightNumber($database, freeFlightFiledNumber($row, $input), true);
            if ($numbering === null)
                refuse(422, 'No airline is available for free flights', 'invalid_request');
            $code = strtoupper($numbering['code']);
            $flightNumber = strtoupper($numbering['flightnum']);
            $departure = freeFlightRowAirport($database, $row, 'depicao');
            $arrival = filedArrival($database, $row, $plannedArrival);
            $aircraftId = filedFreeAircraftId($database, $row, $input, $pilot['ranklevel'], $placeholders['aircraftID']);
            $cruise = $row['cruise'] === null ? '' : (string) intval($row['cruise']);
            $filedRoute = coreSafeRoute($input['route'], 'flight ' . $row['uuid']);

            // phpVMS takes a PIREP's flight type and finances from the schedule with its code and number, so a disabled one stands in while it files.
            $scheduleId = insertCharterSchedule($database, array(
                'code' => $code,
                'number' => $flightNumber,
                'dep' => $departure,
                'arr' => $arrival,
                'route' => $filedRoute,
                'aircraft' => $aircraftId,
                'level' => strlen($cruise) <= SCHEDULE_FLIGHT_LEVEL_MAX_LENGTH ? $cruise : '',
                'distance' => freeFlightDistance($database, $departure, $arrival),
                'price' => moduleConfig()['charter']['pricePerPassenger'],
                'type' => FREE_FLIGHT_TYPE,
                'deptime' => '',
                'arrtime' => '',
                'flighttime' => 0,
                'notes' => FREE_FLIGHT_SCHEDULE_NOTES
            ));
            if ($scheduleId === false)
                error(500, 'Failed submitting PIREP');
            // A refusal or error exits without coming back here.
            register_shutdown_function('removeCharterSchedule', $database, $scheduleId);

            $data = array_merge(filedPirepData($pilotID, $input, $flightLog, filedScheduleType($code, $flightNumber), $userAgent, $filedRoute), array(
                'code' => $code,
                'flightnum' => $flightNumber,
                'depicao' => $departure,
                'arricao' => $arrival,
                'aircraft' => $aircraftId,
            ));
            $filing = array('code' => $code, 'flightnum' => $flightNumber, 'arricao' => $arrival, 'plannedArrival' => $plannedArrival);

            // FilePIREP removes some bid of the pilot with the same code and flight number; an unconfirmed filing whose
            // PIREP did not get in may have removed one already.
            $otherBids = mergedBids($isUnconfirmed ? recoveredRemovedBids($database, storedRemovedBids($row), true) : array(), otherBidsOnFlight($database, $pilotID, 0, $code, $flightNumber));
            $filed = filePirep($database, $pilotID, $data, function ($afterPirepId) use ($database, $pilotID, $row, $data, $plannedArrival, $otherBids) {
                return recordFilingAttempt($database, $pilotID, $row['uuid'], $afterPirepId, null, $data, $plannedArrival, $otherBids);
            }, function () use ($database, $pilotID, $row) {
                reopenFlight($database, $pilotID, $row['uuid']);
            });
            removeCharterSchedule($database, $scheduleId);
            if ($filed === null) {
                reopenFlight($database, $pilotID, $row['uuid']);
                restoreRemovedBids($database, $otherBids, $code, $flightNumber, 0);
                error(500, 'Failed submitting PIREP');
            }
        }
        list($pirepID, $isNewPirep) = $filed;

        markFreeFlightFiled($database, $pilotID, $row['uuid'], $pirepID);
        $plannedArrival = strtoupper($filing['plannedArrival']);
        $arrival = strtoupper($filing['arricao']);
        $isDiverted = $arrival !== $plannedArrival;
        if ($isNewPirep) {
            recordFiledFlightValues($database, $pilotID, $pirepID, $filedValues, $row['uuid'], $isDiverted ? $plannedArrival : null);
            if ($isDiverted)
                recordDiversionComment($database, $pilotID, $pirepID, $plannedArrival, $arrival);
        }
        restoreRemovedBids($database, $otherBids, $filing['code'], $filing['flightnum'], $pirepID);

        $locationData = fetchAfterFiling($database, 'SELECT heading, latitude, longitude FROM smartCARS3_OngoingFlights WHERE pilotID=? AND uuid=? ORDER BY timestamp DESC, id DESC', array($pilotID, $row['uuid']));
        if ($locationData === null && $isNewPirep)
            error_log('smartCARS: the locations of flight ' . $row['uuid'] . ' could not be read, its positions are kept');
        if (arePositionsStored($database, $pilotID, $pirepID, $isNewPirep, $locationData, $flightData))
            runModuleStatement($database, 'DELETE FROM smartCARS3_OngoingFlights WHERE pilotID=? AND uuid=?', array($pilotID, $row['uuid']));
        return $pirepID;
    });
}

$flight = requestedFlight($database, $pilotID, $_POST);
if ($flight['row'] === null && $flight['bidID'] === null)
    refuseUnnamedFlight($flight);
$userAgent = isset($_SERVER['HTTP_USER_AGENT']) ? $_SERVER['HTTP_USER_AGENT'] : null;
if ($flight['row'] !== null && $flight['row']['kind'] === 'free')
    $pirepID = completeFreeFlight($database, $pilot, $pilotID, $flight, $_POST, $userAgent);
else
    $pirepID = completeBookedFlight($database, $pilot, $pilotID, $flight, $_POST, $userAgent);

$answer = array('pirepID' => $pirepID);
$status = filedStatus($database, $pirepID);
if ($status !== null)
    $answer['status'] = $status;
echo (json_encode($answer));
