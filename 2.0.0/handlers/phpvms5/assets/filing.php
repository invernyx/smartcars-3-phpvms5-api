<?php
require_once(__DIR__ . '/client.php');
require_once(__DIR__ . '/units.php');

define('FILED_FLIGHT_RETENTION_SECONDS', 7 * 24 * 3600);
define('BID_LOCK_TIMEOUT_SECONDS', 10);

function withBidLock(Database $database, $bidId, callable $work)
{
    // GET_LOCK names are server-wide, so the database name keeps two sites on one MySQL server apart.
    $lockName = 'smartcars_' . substr(md5(dbName), 0, 8) . '_bid_' . intval($bidId);
    $lock = $database->fetch('SELECT GET_LOCK(?, ?) AS isObtained', array($lockName, BID_LOCK_TIMEOUT_SECONDS));
    if ($lock === null)
        error(500, 'The flight could not be locked');
    if (intval($lock[0]['isObtained']) !== 1)
        refuse(409, 'This flight is being filed, try again in a moment', 'flight_busy');

    // A refusal inside $work exits without coming back here; MySQL releases the lock when the request's connection closes.
    $result = $work();
    try {
        $database->fetch('SELECT RELEASE_LOCK(?)', array($lockName));
    } catch (Exception $e) {
        error_log('smartCARS: the lock on bid ' . intval($bidId) . ' could not be released: ' . $e->getMessage());
    }
    return $result;
}

function filedPirepId(Database $database, $pilotId, $bidId)
{
    $rows = $database->fetch('SELECT pirepID FROM smartCARS3_FiledFlights WHERE pilotID = ? AND bidID = ?', array($pilotId, $bidId));
    if ($rows === null)
        error(500, 'The flight could not be checked');
    if ($rows === array())
        return null;
    return intval($rows[0]['pirepID']);
}

function recordFiledFlight(Database $database, $pilotId, $bidId, $pirepId)
{
    $now = time();
    runModuleStatement($database, 'DELETE FROM smartCARS3_FiledFlights WHERE filedAt < ?', array($now - FILED_FLIGHT_RETENTION_SECONDS));
    // MySQL 5.7 hands a deleted bid's id out again after a restart, so an older record for it is replaced.
    return runModuleStatement($database, 'INSERT INTO smartCARS3_FiledFlights (pilotID, bidID, pirepID, filedAt) VALUES (?, ?, ?, ?) ON DUPLICATE KEY UPDATE pirepID = VALUES(pirepID), filedAt = VALUES(filedAt)', array($pilotId, $bidId, $pirepId, $now));
}

function otherBidsOnFlight(Database $database, $pilotId, $bidId, $code, $flightNumber)
{
    $bids = $database->fetch('SELECT b.bidid, b.pilotid, b.routeid, b.dateadded FROM ' . dbPrefix . 'bids b INNER JOIN ' . dbPrefix . 'schedules s ON s.id = b.routeid WHERE b.pilotid = ? AND s.code = ? AND s.flightnum = ? AND b.bidid <> ?', array($pilotId, $code, $flightNumber, $bidId));
    if ($bids === null)
        error(500, 'The flight could not be checked');
    return $bids;
}

function fetchAfterFiling(Database $database, $query, $parameters)
{
    try {
        return $database->fetch($query, $parameters);
    } catch (Exception $e) {
        error_log('smartCARS: ' . $query . ' failed: ' . $e->getMessage());
        return null;
    }
}

function restoreRemovedBids(Database $database, array $bids, $code, $flightNumber, $pirepId)
{
    foreach ($bids as $bid) {
        $remaining = fetchAfterFiling($database, 'SELECT bidid FROM ' . dbPrefix . 'bids WHERE bidid = ?', array($bid['bidid']));
        if ($remaining === null) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' could not be checked after filing');
            continue;
        }
        if ($remaining !== array())
            continue;
        // A complete of that bid running at the same time filed it.
        $filed = fetchAfterFiling($database, 'SELECT pirepID FROM smartCARS3_FiledFlights WHERE pilotID = ? AND bidID = ?', array($bid['pilotid'], $bid['bidid']));
        if ($filed === null) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' was not restored: its filing could not be checked');
            continue;
        }
        if ($filed !== array())
            continue;
        // A complete of that bid whose filing record failed leaves only its PIREP, filed after the bid was booked.
        $laterPireps = fetchAfterFiling($database, 'SELECT pirepid FROM ' . dbPrefix . 'pireps WHERE pilotid = ? AND code = ? AND flightnum = ? AND pirepid <> ? AND submitdate >= ? LIMIT 1', array($bid['pilotid'], $code, $flightNumber, $pirepId, $bid['dateadded']));
        if ($laterPireps === null) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' was not restored: the PIREPs of its flight could not be checked');
            continue;
        }
        if ($laterPireps !== array()) {
            error_log('smartCARS: bid ' . $bid['bidid'] . ' was not restored: a PIREP of its flight was filed after it was booked');
            continue;
        }
        runModuleStatement($database, 'INSERT INTO ' . dbPrefix . 'bids (bidid, pilotid, routeid, dateadded) VALUES (?, ?, ?, ?)', array($bid['bidid'], $bid['pilotid'], $bid['routeid'], $bid['dateadded']));
        runModuleStatement($database, 'UPDATE ' . dbPrefix . 'schedules SET bidid = ? WHERE id = ? AND bidid = 0', array($bid['bidid'], $bid['routeid']));
    }
}

define('FILED_SCORE_MAX', 100);
define('FILED_NETWORK_MAX_LENGTH', 32);
define('FILED_SIM_VERSION_MAX_LENGTH', 64);
define('FILED_MINUTES_PER_HOUR', 60);
define('UTC_TIME_PATTERN', '/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/');

function finiteNumber($value)
{
    if (!is_int($value) && !is_float($value) && !(is_string($value) && is_numeric($value)))
        return null;
    $number = floatval($value);
    return is_finite($number) ? $number : null;
}

function positiveNumber($value)
{
    $number = finiteNumber($value);
    return $number !== null && $number > 0 ? $number : null;
}

function wholeCount($value)
{
    $number = finiteNumber($value);
    return $number !== null && $number >= 0 && floor($number) === $number ? intval($number) : null;
}

function utcTime($value)
{
    if (!is_string($value) || preg_match(UTC_TIME_PATTERN, $value) !== 1)
        return null;
    try {
        $time = new DateTime($value, new DateTimeZone('UTC'));
    } catch (Exception $e) {
        error_log('smartCARS: ignoring the unreadable time ' . $value . ': ' . $e->getMessage());
        return null;
    }
    return $time->setTimezone(new DateTimeZone('UTC'));
}

function shortText($value, $maxLength)
{
    if (!is_string($value) || trim($value) === '')
        return null;
    return substr(trim($value), 0, $maxLength);
}

function filedFlightValues(array $input)
{
    $score = finiteNumber(isset($input['score']) ? $input['score'] : null);
    $cruiseLevel = positiveNumber(isset($input['cruiseLevel']) ? $input['cruiseLevel'] : null);
    $blockTime = positiveNumber(isset($input['blockTime']) ? $input['blockTime'] : null);
    $cargo = finiteNumber(isset($input['cargo']) ? $input['cargo'] : null);
    $blockOff = utcTime(isset($input['blockOffTime']) ? $input['blockOffTime'] : null);
    $blockOn = utcTime(isset($input['blockOnTime']) ? $input['blockOnTime'] : null);
    if ($blockOff !== null && $blockOn !== null && $blockOff > $blockOn) {
        error_log('smartCARS: the filed block off time is after the block on time, both are ignored');
        $blockOff = null;
        $blockOn = null;
    }
    return array(
        'score' => $score !== null && $score >= 0 && $score <= FILED_SCORE_MAX ? intval(round($score)) : null,
        'cruiseLevel' => $cruiseLevel === null ? null : intval(round($cruiseLevel)),
        'blockFuel' => positiveNumber(isset($input['blockFuel']) ? $input['blockFuel'] : null),
        'zfw' => positiveNumber(isset($input['zfw']) ? $input['zfw'] : null),
        'blockOffTime' => $blockOff === null ? null : $blockOff->format('Y-m-d H:i:s'),
        'blockOnTime' => $blockOn === null ? null : $blockOn->format('Y-m-d H:i:s'),
        'blockTime' => $blockTime === null ? null : intval(round($blockTime * FILED_MINUTES_PER_HOUR)),
        'passengers' => wholeCount(isset($input['passengers']) ? $input['passengers'] : null),
        'cargo' => $cargo !== null && $cargo >= 0 ? $cargo : null,
        'network' => shortText(isset($input['network']) ? $input['network'] : null, FILED_NETWORK_MAX_LENGTH),
        'simVersion' => shortText(isset($input['simVersion']) ? $input['simVersion'] : null, FILED_SIM_VERSION_MAX_LENGTH),
    );
}

function recordFiledFlightValues(Database $database, $pilotId, $pirepId, array $values)
{
    // A PIREP id MySQL hands out again after a restart replaces the row of the deleted PIREP.
    return runModuleStatement(
        $database,
        'REPLACE INTO smartCARS3_PirepData (pirepID, pilotID, ' . implode(', ', array_keys($values)) . ', filedAt) VALUES (?, ?, ' . implode(', ', array_fill(0, count($values), '?')) . ', ?)',
        array_merge(array($pirepId, $pilotId), array_values($values), array(time()))
    );
}

function filedLoad(array $input, $flightType, $userAgent)
{
    $flightType = strtoupper((string) $flightType);
    if ($flightType === 'C') {
        $cargo = finiteNumber(isset($input['cargo']) ? $input['cargo'] : null);
        if ($cargo !== null && $cargo >= 0)
            return intval(round(lbsToCargo($cargo)));
    } else {
        $passengers = wholeCount(isset($input['passengers']) ? $input['passengers'] : null);
        if ($passengers !== null)
            return $passengers;
    }
    // smartCARS 4's remainingLoad is a payload weight in lbs; an empty load makes phpVMS use its load factor.
    if (isSmartCarsFourOrLater($userAgent))
        return '';
    return $input['remainingLoad'];
}

function filedDistance(array $input)
{
    $distanceFlown = positiveNumber(isset($input['distanceFlown']) ? $input['distanceFlown'] : null);
    // An empty distance makes phpVMS compute the airport-to-airport distance.
    return $distanceFlown === null ? '' : intval(round(nmToVaDistance($distanceFlown)));
}

function aircraftRefusal(Database $database, $aircraftId, $pilotRankLevel)
{
    $aircraft = fetchAfterFiling($database, 'SELECT enabled, ranklevel FROM ' . dbPrefix . 'aircraft WHERE id = ?', array($aircraftId));
    if ($aircraft === null)
        error(500, 'The flight could not be checked');
    if ($aircraft === array())
        return 'it does not exist';
    if (intval($aircraft[0]['enabled']) !== 1)
        return 'it is disabled';
    if (Config::Get('RESTRICT_AIRCRAFT_RANKS') === true && intval($aircraft[0]['ranklevel']) > intval($pilotRankLevel))
        return 'the pilot\'s rank does not allow it';
    return null;
}

function bookedAircraftId(Database $database, $bidId, $scheduleAircraft)
{
    $bidAircraft = fetchAfterFiling($database, 'SELECT aircraftID FROM smartCARS3_BidAircraft WHERE bidID = ?', array($bidId));
    if ($bidAircraft === null || $bidAircraft === array())
        return intval($scheduleAircraft);
    return intval($bidAircraft[0]['aircraftID']);
}

function filedAircraftId(Database $database, $bidId, $sentAircraft, $scheduleAircraft, $pilotRankLevel)
{
    $sentAircraft = intval($sentAircraft);
    $refusal = aircraftRefusal($database, $sentAircraft, $pilotRankLevel);
    if ($refusal === null)
        return $sentAircraft;
    $bookedAircraft = bookedAircraftId($database, $bidId, $scheduleAircraft);
    if ($bookedAircraft !== $sentAircraft)
        error_log('smartCARS: bid ' . intval($bidId) . ' files aircraft ' . $bookedAircraft . ' instead of ' . $sentAircraft . ': ' . $refusal);
    return $bookedAircraft;
}

function filedStatus(Database $database, $pirepId)
{
    $statuses = array(0 => 'pending', 1 => 'accepted', 2 => 'rejected');
    $rows = fetchAfterFiling($database, 'SELECT accepted FROM ' . dbPrefix . 'pireps WHERE pirepid = ?', array($pirepId));
    if ($rows === null || $rows === array())
        return null;
    $accepted = intval($rows[0]['accepted']);
    return isset($statuses[$accepted]) ? $statuses[$accepted] : null;
}
