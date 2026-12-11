<?php
require_once __DIR__ . '/../assets/search.php';

if (isset($_GET['routes']) && in_array($_GET['routes'], array('1', 'true'), true)) {
    $filter = searchScheduleFilter($database, $_GET);
    $totals = searchFetch(
        $database,
        'SELECT COUNT(DISTINCT s.depicao, s.arricao) AS routes FROM ' . dbPrefix . 'schedules AS s' . scheduleWhereSql($filter),
        $filter['parameters']
    );
    $minutesSql = flightTimeMinutesSql('s.flighttime');
    $rows = searchFetch(
        $database,
        'SELECT s.depicao AS departure, s.arricao AS arrival, COUNT(*) AS flights, MIN(' . scheduleDistanceNmSql() . ') AS distance,'
            . ' MIN(' . $minutesSql . ') AS minimumMinutes, MAX(' . $minutesSql . ') AS maximumMinutes, MIN(' . routeKeySql() . ') AS routeKey'
            . ' FROM ' . dbPrefix . 'schedules AS s' . routeAirportJoinsSql() . scheduleWhereSql($filter)
            . ' GROUP BY s.depicao, s.arricao ORDER BY routeKey, s.depicao, s.arricao LIMIT ' . DESTINATION_ROUTES_LIMIT,
        $filter['parameters']
    );
    $routes = array();
    foreach ($rows as $row) {
        $routes[] = array(
            'departure' => (string) $row['departure'],
            'arrival' => (string) $row['arrival'],
            'flights' => intval($row['flights']),
            'distance' => floatval($row['distance']),
            'minimumFlightTime' => round(intval($row['minimumMinutes']) / 60, 2),
            'maximumFlightTime' => round(intval($row['maximumMinutes']) / 60, 2),
        );
    }
    header(TOTAL_ROUTES_HEADER . ': ' . intval($totals[0]['routes']));
    echo json_encode($routes);
    exit;
}

$departure = isset($_GET['departure']) && is_string($_GET['departure']) ? strtoupper(trim($_GET['departure'])) : '';
if ($departure === '')
    refuse(400, 'departure is required', 'invalid_request');

$departureAirports = knownAirports($database, array($departure));
if ($departureAirports === array()) {
    echo json_encode(array());
    exit;
}

$rows = searchFetch(
    $database,
    'SELECT arr.icao AS icao, COUNT(*) AS flights FROM ' . dbPrefix . 'schedules AS s'
        . ' INNER JOIN ' . dbPrefix . 'airports AS arr ON arr.icao = s.arricao'
        . ' WHERE s.depicao = ? AND s.enabled = 1 AND s.depicao <> s.arricao'
        . ' GROUP BY arr.icao ORDER BY flights DESC, arr.icao',
    array($departureAirports[0])
);
$destinations = array();
foreach ($rows as $row)
    $destinations[] = array('icao' => $row['icao'], 'flights' => intval($row['flights']));
echo json_encode($destinations);
