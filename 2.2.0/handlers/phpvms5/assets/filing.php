<?php
require_once(__DIR__ . '/client.php');
require_once(__DIR__ . '/locks.php');
require_once(__DIR__ . '/units.php');

define('FILED_FLIGHT_RETENTION_SECONDS', 7 * 24 * 3600);

function withPilotLock(Database $database, $pilotId, callable $work)
{
    return withModuleLock($database, 'pilot_' . intval($pilotId), 'the flights of pilot ' . intval($pilotId), $work);
}

function withModuleLock(Database $database, $name, $label, callable $work)
{
    $lockName = moduleLockName($name);
    $lock = $database->fetch('SELECT GET_LOCK(?, ?) AS isObtained', array($lockName, FLIGHT_LOCK_TIMEOUT_SECONDS));
    if ($lock === null) {
        error_log('smartCARS: the lock on ' . $label . ' could not be taken: ' . describeDatabaseError($database));
        error(500, 'The flight could not be locked');
    }
    if (intval($lock[0]['isObtained']) !== 1)
        refuse(409, 'This flight is being filed, try again in a moment', 'flight_busy');

    // A refusal inside $work exits without coming back here; MySQL releases the lock when the request's connection closes.
    $result = $work();
    // A release that fails is left: MySQL frees the lock with the connection at the end of the request.
    $database->fetch('SELECT RELEASE_LOCK(?)', array($lockName));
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

function mergedBids(array $stored, array $live)
{
    $bids = array();
    foreach (array_merge($stored, $live) as $bid)
        $bids[intval($bid['bidid'])] = $bid;
    return array_values($bids);
}

function fetchAfterFiling(Database $database, $query, $parameters)
{
    $rows = $database->fetch($query, $parameters);
    if ($rows === null)
        error_log('smartCARS: ' . $query . ' failed: ' . describeDatabaseError($database));
    return $rows;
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
define('MYSQL_INT_MAX', 2147483647);
define('MYSQL_INT_MIN', -2147483648);
define('MYSQL_SMALLINT_MAX', 32767);
define('MYSQL_FLOAT_MAX', 3.402823466E+38);
define('MYSQL_DATETIME_MIN_YEAR', 1000);
define('MYSQL_DATETIME_MAX_YEAR', 9999);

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
    return $number !== null && $number >= 0 && $number <= MYSQL_INT_MAX && floor($number) === $number ? intval($number) : null;
}

function inputValue(array $input, $name)
{
    return isset($input[$name]) ? $input[$name] : null;
}

function roundedInt($number, $max = MYSQL_INT_MAX)
{
    if ($number === null)
        return null;
    $rounded = round($number);
    return $rounded <= $max ? intval($rounded) : null;
}

function storableFloat($number)
{
    return $number !== null && abs($number) <= MYSQL_FLOAT_MAX ? $number : null;
}

function utcTime($value)
{
    if (!is_string($value) || preg_match(UTC_TIME_PATTERN, $value) !== 1)
        return null;
    try {
        $time = new DateTime($value, new DateTimeZone('UTC'));
    } catch (Exception $e) {
        error_log('smartCARS: ignoring the unreadable time ' . json_encode($value) . ': ' . $e->getMessage());
        return null;
    }
    $time->setTimezone(new DateTimeZone('UTC'));
    $year = intval($time->format('Y'));
    return $year >= MYSQL_DATETIME_MIN_YEAR && $year <= MYSQL_DATETIME_MAX_YEAR ? $time : null;
}

function storableText($value, $maxLength)
{
    if (!is_string($value) || trim($value) === '')
        return null;
    $text = trim($value);
    // phpVMS 5 databases are often latin1, and the module's tables take the database's charset.
    if (preg_match('/^[\x20-\x7E]*$/', $text) !== 1)
        return null;
    return strlen($text) <= $maxLength ? $text : null;
}

function filedFlightValues(array $input)
{
    $score = finiteNumber(inputValue($input, 'score'));
    $blockTime = positiveNumber(inputValue($input, 'blockTime'));
    $cargo = finiteNumber(inputValue($input, 'cargo'));
    $blockOff = utcTime(inputValue($input, 'blockOffTime'));
    $blockOn = utcTime(inputValue($input, 'blockOnTime'));
    if ($blockOff !== null && $blockOn !== null && $blockOff > $blockOn) {
        error_log('smartCARS: the filed block off time is after the block on time, both are ignored');
        $blockOff = null;
        $blockOn = null;
    }
    return array(
        'score' => $score !== null && $score >= 0 && $score <= FILED_SCORE_MAX ? intval(round($score)) : null,
        'cruiseLevel' => roundedInt(positiveNumber(inputValue($input, 'cruiseLevel'))),
        'blockFuel' => storableFloat(positiveNumber(inputValue($input, 'blockFuel'))),
        'zfw' => storableFloat(positiveNumber(inputValue($input, 'zfw'))),
        'blockOffTime' => $blockOff === null ? null : $blockOff->format('Y-m-d H:i:s'),
        'blockOnTime' => $blockOn === null ? null : $blockOn->format('Y-m-d H:i:s'),
        'blockTime' => roundedInt($blockTime === null ? null : $blockTime * FILED_MINUTES_PER_HOUR),
        'passengers' => wholeCount(inputValue($input, 'passengers')),
        'cargo' => $cargo !== null && $cargo >= 0 ? storableFloat($cargo) : null,
        'network' => storableText(inputValue($input, 'network'), FILED_NETWORK_MAX_LENGTH),
        'simVersion' => storableText(inputValue($input, 'simVersion'), FILED_SIM_VERSION_MAX_LENGTH),
    );
}

function recordFiledFlightValues(Database $database, $pilotId, $pirepId, array $values, $trackingId = null, $plannedArrival = null)
{
    $values['trackingID'] = $trackingId;
    $values['plannedArrival'] = $plannedArrival;
    // A PIREP id MySQL hands out again after a restart replaces the row of the deleted PIREP.
    return runModuleStatement(
        $database,
        'REPLACE INTO smartCARS3_PirepData (pirepID, pilotID, ' . implode(', ', array_keys($values)) . ', filedAt) VALUES (?, ?, ' . implode(', ', array_fill(0, count($values), '?')) . ', ?)',
        array_merge(array($pirepId, $pilotId), array_values($values), array(time()))
    );
}

function recordDiversionComment(Database $database, $pilotId, $pirepId, $plannedArrival, $diversion)
{
    return runModuleStatement(
        $database,
        'INSERT INTO ' . dbPrefix . 'pirepcomments (pirepid, pilotid, comment, postdate) VALUES (?, ?, ?, NOW())',
        array($pirepId, $pilotId, 'Diverted from ' . $plannedArrival . ' to ' . $diversion)
    );
}

function filedLoad(array $input, $flightType, $userAgent)
{
    // A load phpVMS's int column cannot hold counts as not sent, so it never fails phpVMS's insert.
    if (strtoupper((string) $flightType) === 'C') {
        $cargo = finiteNumber(inputValue($input, 'cargo'));
        $load = $cargo !== null && $cargo >= 0 ? roundedInt(lbsToCargo($cargo)) : null;
    } else {
        $load = wholeCount(inputValue($input, 'passengers'));
    }
    if ($load !== null)
        return $load;
    // smartCARS 4's remainingLoad is a payload weight in lbs; an empty load makes phpVMS use its load factor.
    if (isSmartCarsFourOrLater($userAgent))
        return '';
    $remainingLoad = finiteNumber(inputValue($input, 'remainingLoad'));
    if ($remainingLoad === null || round($remainingLoad) < MYSQL_INT_MIN || round($remainingLoad) > MYSQL_INT_MAX)
        return '';
    return intval(round($remainingLoad));
}

function filedDistance(array $input)
{
    $distanceFlown = positiveNumber(inputValue($input, 'distanceFlown'));
    $distance = $distanceFlown === null ? null : roundedInt(nmToVaDistance($distanceFlown), MYSQL_SMALLINT_MAX);
    // An empty distance makes phpVMS compute the airport-to-airport distance; its column is a smallint.
    return $distance === null ? '' : $distance;
}

function aircraftRefusal(Database $database, $aircraftId, $pilotRankLevel)
{
    $aircraft = fetchAfterFiling($database, 'SELECT enabled, ranklevel FROM ' . dbPrefix . 'aircraft WHERE id = ?', array($aircraftId));
    if ($aircraft === null)
        error(500, 'The flight could not be checked');
    if ($aircraft === array())
        return array('code' => 'aircraft_not_available', 'reason' => 'it does not exist');
    if (intval($aircraft[0]['enabled']) !== 1)
        return array('code' => 'aircraft_not_available', 'reason' => 'it is disabled');
    if (Config::Get('RESTRICT_AIRCRAFT_RANKS') === true && intval($aircraft[0]['ranklevel']) > intval($pilotRankLevel))
        return array('code' => 'aircraft_not_allowed', 'reason' => 'the pilot\'s rank does not allow it');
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
        error_log('smartCARS: bid ' . intval($bidId) . ' files aircraft ' . $bookedAircraft . ' instead of ' . $sentAircraft . ': ' . $refusal['reason']);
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
