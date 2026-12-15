<?php
require_once __DIR__ . '/units.php';

define('SEARCH_PAGE_LIMIT', 250);
define('DESTINATION_ROUTES_LIMIT', 2000);
define('UNKNOWN_ROUTE_KEY', 999999999);
define('EARTH_RADIUS_NM', 3440.065);
define('TOTAL_FLIGHTS_HEADER', 'X-SmartCARS-Total-Flights');
define('TOTAL_ROUTES_HEADER', 'X-SmartCARS-Total-Routes');
define('NEXT_CURSOR_HEADER', 'X-SmartCARS-Next-Cursor');
define('INVALID_CURSOR_MESSAGE', 'Invalid cursor');
// phpVMS 5 schedule airports are free text (varchar(4), empty allowed) in a latin1 column, which MySQL reads as
// cp1252: a cursor airport is anything that column can hold, so a cursor the module wrote always reads back.
define('CURSOR_AIRPORT_PATTERN', '/^[\x{00}-\x{7F}\x{81}\x{8D}\x{8F}\x{90}\x{9D}\x{A0}-\x{FF}\x{152}\x{153}\x{160}\x{161}\x{178}\x{17D}\x{17E}\x{192}\x{2C6}\x{2DC}\x{2013}\x{2014}\x{2018}-\x{201A}\x{201C}-\x{201E}\x{2020}-\x{2022}\x{2026}\x{2030}\x{2039}\x{203A}\x{20AC}\x{2122}]{0,4}\z/u');
define('AIRPORT_CODE_PATTERN', '/^[\x20-\x7E]{1,5}$/');
// Each batch re-sorts the filtered schedules, so batches are large enough that a typical timetable is one or two reads.
define('PER_ARRIVAL_CANDIDATE_BATCH', 2000);

function newScheduleFilter()
{
    return array(
        'conditions' => array('s.enabled = 1', 's.depicao <> s.arricao'),
        'parameters' => array(),
    );
}

function addScheduleCondition(array &$filter, $condition, array $parameters = array())
{
    $filter['conditions'][] = $condition;
    $filter['parameters'] = array_merge($filter['parameters'], $parameters);
}

function scheduleWhereSql(array $filter)
{
    return ' WHERE ' . implode(' AND ', $filter['conditions']);
}

function sqlPlaceholders($count)
{
    return implode(', ', array_fill(0, $count, '?'));
}

function routeAirportJoinsSql()
{
    return ' LEFT JOIN ' . dbPrefix . 'airports AS dpt ON dpt.icao = s.depicao'
        . ' LEFT JOIN ' . dbPrefix . 'airports AS arr ON arr.icao = s.arricao';
}

function routeKeySql()
{
    return 'COALESCE(CASE WHEN (dpt.lat = 0 AND dpt.lng = 0) OR (arr.lat = 0 AND arr.lng = 0) THEN NULL ELSE ROUND('
        . EARTH_RADIUS_NM . ' * 2 * ASIN(LEAST(1, SQRT(POWER(SIN(RADIANS(arr.lat - dpt.lat) / 2), 2)'
        . ' + COS(RADIANS(dpt.lat)) * COS(RADIANS(arr.lat)) * POWER(SIN(RADIANS(arr.lng - dpt.lng) / 2), 2)))) * 1000) END, '
        . UNKNOWN_ROUTE_KEY . ')';
}

function routeOrderSql()
{
    return ' ORDER BY routeKey, s.depicao, s.arricao, s.id';
}

// Both the sent distance and the distance filters use this one expression, so a filter of the distance shown
// matches that schedule on every unit, even where MySQL and PHP would round a .x5 differently.
function scheduleDistanceNmSql()
{
    return 'ROUND(s.distance / ' . number_format(nauticalMileFactor(), 6, '.', '') . ', 1)';
}

function scheduleFlightColumnsSql()
{
    return 's.id, s.code, s.flightnum AS number, s.flighttype AS type, s.depicao AS departureAirport,'
        . ' s.arricao AS arrivalAirport, s.route, s.aircraft, s.flightlevel AS flightLevel,'
        . ' ' . scheduleDistanceNmSql() . ' AS distance, s.deptime AS departureTime, s.arrtime AS arrivalTime,'
        . ' ' . flightTimeMinutesSql('s.flighttime') . ' AS flightMinutes, s.daysofweek AS daysOfWeek, s.notes';
}

function searchFetch(Database $database, $query, array $parameters)
{
    $rows = $database->fetch($query, $parameters);
    if ($rows === null) {
        error_log('smartCARS: a schedule search query failed');
        error(500, 'The flights could not be searched');
    }
    return $rows;
}

function isAirportCode($value)
{
    return is_string($value) && preg_match(AIRPORT_CODE_PATTERN, $value) === 1;
}

function knownAirports(Database $database, array $icaos)
{
    $icaos = array_values(array_unique(array_filter($icaos, 'isAirportCode')));
    if ($icaos === array())
        return array();
    $rows = searchFetch($database, 'SELECT icao FROM ' . dbPrefix . 'airports WHERE icao IN (' . sqlPlaceholders(count($icaos)) . ')', $icaos);
    $known = array();
    foreach ($rows as $row)
        $known[] = $row['icao'];
    return $known;
}

function isSearchValueGiven(array $source, $name)
{
    return isset($source[$name]) && $source[$name] !== '';
}

function addRangeConditions(array &$filter, array $source)
{
    $distanceSql = scheduleDistanceNmSql();
    // The flight time as sent (scheduleFlightOutput), so a bound of the time shown matches that schedule.
    $hoursSql = 'ROUND(' . flightTimeMinutesSql('s.flighttime') . ' / 60, 2)';
    $ranges = array(
        'minimumDistance' => array($distanceSql, '>='),
        'maximumDistance' => array($distanceSql, '<='),
        'minimumFlightTime' => array($hoursSql, '>='),
        'maximumFlightTime' => array($hoursSql, '<='),
    );
    foreach ($ranges as $name => $range) {
        if (!isSearchValueGiven($source, $name))
            continue;
        assertData($source, array($name => 'float'));
        addScheduleCondition($filter, $range[0] . ' ' . $range[1] . ' ?', array(floatval($source[$name])));
    }
}

function sameAircraftNameSql($aircraftCount)
{
    return 'CAST(s.aircraft AS UNSIGNED) IN (SELECT named.id FROM ' . dbPrefix . 'aircraft AS named WHERE named.name IN'
        . ' (SELECT chosen.name FROM ' . dbPrefix . 'aircraft AS chosen WHERE chosen.id IN (' . sqlPlaceholders($aircraftCount) . ')))';
}

function searchScheduleFilter(Database $database, array $source)
{
    $filter = newScheduleFilter();
    $airportColumns = array('departureAirport' => 's.depicao', 'arrivalAirport' => 's.arricao');
    foreach ($airportColumns as $name => $column) {
        if (!isSearchValueGiven($source, $name) || !is_string($source[$name]))
            continue;
        $known = knownAirports($database, array(trim($source[$name])));
        if ($known !== array())
            addScheduleCondition($filter, $column . ' = ?', array($known[0]));
    }

    addRangeConditions($filter, $source);

    $callsign = isset($source['callsign']) && is_string($source['callsign']) ? strtoupper(trim($source['callsign'])) : '';
    if ($callsign !== '' && preg_match('/^[\x20-\x7E]+$/', $callsign) !== 1)
        addScheduleCondition($filter, '1 = 0');
    elseif ($callsign !== '')
        addScheduleCondition($filter, 'UPPER(CONCAT(s.code, s.flightnum)) LIKE ?', array('%' . addcslashes($callsign, '\\%_') . '%'));

    if (isset($source['aircraft']) && is_numeric($source['aircraft']))
        addScheduleCondition($filter, sameAircraftNameSql(1), array(intval($source['aircraft'])));

    return $filter;
}

function searchPageLimit($value)
{
    $limit = is_numeric($value) ? intval($value) : 0;
    return $limit < 1 || $limit > SEARCH_PAGE_LIMIT ? SEARCH_PAGE_LIMIT : $limit;
}

// Answers null for no cursor and false for one that cannot be read.
function decodeSearchCursor($raw)
{
    if ($raw === null || $raw === '')
        return null;
    if (!is_string($raw) || preg_match('/^[A-Za-z0-9_-]+$/', $raw) !== 1)
        return false;
    $base64 = strtr($raw, '-_', '+/');
    $base64 .= str_repeat('=', (4 - strlen($base64) % 4) % 4);
    $json = base64_decode($base64, true);
    if ($json === false)
        return false;
    $cursor = json_decode($json, true);
    if (
        !is_array($cursor)
        || !isset($cursor['k']) || !is_int($cursor['k'])
        || !isset($cursor['d']) || !is_string($cursor['d']) || preg_match(CURSOR_AIRPORT_PATTERN, $cursor['d']) !== 1
        || !isset($cursor['a']) || !is_string($cursor['a']) || preg_match(CURSOR_AIRPORT_PATTERN, $cursor['a']) !== 1
        || !isset($cursor['i']) || !is_string($cursor['i']) || preg_match('/^\d+$/', $cursor['i']) !== 1
    )
        return false;
    return array('k' => $cursor['k'], 'd' => $cursor['d'], 'a' => $cursor['a'], 'i' => $cursor['i']);
}

function refuseInvalidCursor()
{
    refuse(400, INVALID_CURSOR_MESSAGE, 'invalid_request');
}

function encodeSearchCursor(array $row)
{
    return base64UrlEncode(json_encode(array(
        'k' => (int) round((float) $row['routeKey']),
        'd' => (string) $row['departureAirport'],
        'a' => (string) $row['arrivalAirport'],
        'i' => (string) $row['id'],
    )));
}

function scheduleClockTime($value)
{
    $parts = explode(':', (string) $value);
    return count($parts) >= 2 ? $parts[0] . ':' . $parts[1] : (string) $value;
}

function scheduleDaysOfWeek($value)
{
    $names = array('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday');
    $days = array();
    foreach (str_split((string) $value) as $day) {
        if (ctype_digit($day) && intval($day) < count($names))
            $days[] = $names[intval($day)];
    }
    return $days;
}

function scheduleFlightOutput(array $row)
{
    $route = trim((string) $row['route']);
    return array(
        'id' => intval($row['id']),
        'code' => $row['code'],
        'number' => $row['number'],
        'type' => $row['type'],
        'departureAirport' => $row['departureAirport'],
        'arrivalAirport' => $row['arrivalAirport'],
        'alternateAirport' => null,
        'route' => $route === '' ? array() : preg_split('/\s+/', $route),
        'aircraft' => intval($row['aircraft']),
        'flightLevel' => intval($row['flightLevel']),
        'distance' => floatval($row['distance']),
        'departureTime' => scheduleClockTime($row['departureTime']),
        'arrivalTime' => scheduleClockTime($row['arrivalTime']),
        'flightTime' => round(intval($row['flightMinutes']) / 60, 2),
        'daysOfWeek' => scheduleDaysOfWeek($row['daysOfWeek']),
        'notes' => $row['notes'],
    );
}

function sendFlights(array $rows)
{
    $flights = array();
    foreach ($rows as $row)
        $flights[] = scheduleFlightOutput($row);
    echo json_encode($flights);
}

function sendEmptyFlightPage()
{
    header(TOTAL_FLIGHTS_HEADER . ': 0');
    header(TOTAL_ROUTES_HEADER . ': 0');
    echo json_encode(array());
}

function sendFlightPage(Database $database, array $filter, $limit, $cursor)
{
    $totals = searchFetch(
        $database,
        'SELECT COUNT(*) AS flights, COUNT(DISTINCT s.depicao, s.arricao) AS routes FROM ' . dbPrefix . 'schedules AS s' . scheduleWhereSql($filter),
        $filter['parameters']
    );

    $page = $filter;
    if ($cursor !== null)
        addScheduleCondition($page, '(' . routeKeySql() . ', s.depicao, s.arricao, s.id) > (?, ?, ?, ?)', array($cursor['k'], $cursor['d'], $cursor['a'], intval($cursor['i'])));
    $rows = searchFetch(
        $database,
        'SELECT ' . scheduleFlightColumnsSql() . ', ' . routeKeySql() . ' AS routeKey FROM ' . dbPrefix . 'schedules AS s'
            . routeAirportJoinsSql() . scheduleWhereSql($page) . routeOrderSql() . ' LIMIT ' . intval($limit + 1),
        $page['parameters']
    );

    header(TOTAL_FLIGHTS_HEADER . ': ' . intval($totals[0]['flights']));
    header(TOTAL_ROUTES_HEADER . ': ' . intval($totals[0]['routes']));
    if (count($rows) > $limit) {
        $rows = array_slice($rows, 0, $limit);
        header(NEXT_CURSOR_HEADER . ': ' . encodeSearchCursor($rows[$limit - 1]));
    }
    sendFlights($rows);
}

// Candidates are read in route order a batch at a time, so a large timetable is never held in memory at once.
function sendFlightsPerArrival(Database $database, array $filter, $limit, $perArrivalLimit)
{
    $countsByArrival = array();
    $ids = array();
    $after = null;
    do {
        $batch = $filter;
        if ($after !== null)
            addScheduleCondition($batch, '(' . routeKeySql() . ', s.depicao, s.arricao, s.id) > (?, ?, ?, ?)', $after);
        $candidates = searchFetch(
            $database,
            'SELECT s.id, s.depicao, s.arricao, ' . routeKeySql() . ' AS routeKey FROM ' . dbPrefix . 'schedules AS s'
                . routeAirportJoinsSql() . scheduleWhereSql($batch) . routeOrderSql() . ' LIMIT ' . PER_ARRIVAL_CANDIDATE_BATCH,
            $batch['parameters']
        );
        foreach ($candidates as $candidate) {
            $arrival = $candidate['arricao'];
            $countsByArrival[$arrival] = (isset($countsByArrival[$arrival]) ? $countsByArrival[$arrival] : 0) + 1;
            if ($countsByArrival[$arrival] > $perArrivalLimit)
                continue;
            $ids[] = intval($candidate['id']);
            if (count($ids) >= $limit)
                break 2;
        }
        if ($candidates !== array()) {
            $last = $candidates[count($candidates) - 1];
            $after = array((float) $last['routeKey'], $last['depicao'], $last['arricao'], intval($last['id']));
        }
    } while (count($candidates) === PER_ARRIVAL_CANDIDATE_BATCH);
    if ($ids === array()) {
        echo json_encode(array());
        return;
    }
    $rows = searchFetch(
        $database,
        'SELECT ' . scheduleFlightColumnsSql() . ' FROM ' . dbPrefix . 'schedules AS s WHERE s.id IN (' . sqlPlaceholders(count($ids)) . ')',
        $ids
    );
    $position = array_flip($ids);
    usort($rows, function ($left, $right) use ($position) {
        return $position[intval($left['id'])] - $position[intval($right['id'])];
    });
    sendFlights($rows);
}
