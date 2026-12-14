<?php
require_once __DIR__ . '/../../assets/search.php';

define('ARRIVAL_SEARCH_LIST_LIMIT', 1000);

foreach (array('departureAirports', 'arrivalAirports', 'aircraft') as $listName) {
    if (isset($_POST[$listName]) && is_array($_POST[$listName]) && count($_POST[$listName]) > ARRIVAL_SEARCH_LIST_LIMIT)
        refuse(400, $listName . ' may hold at most ' . ARRIVAL_SEARCH_LIST_LIMIT . ' entries', 'invalid_request');
}

$departures = isset($_POST['departureAirports']) ? $_POST['departureAirports'] : null;
if (!is_array($departures) || $departures === array())
    refuse(400, 'departureAirports must be a non-empty array', 'invalid_request');

$perArrivalLimit = isset($_POST['perArrivalLimit']) && is_numeric($_POST['perArrivalLimit']) ? intval($_POST['perArrivalLimit']) : 0;
$isPaged = $perArrivalLimit < 1;
$cursor = null;
if ($isPaged) {
    $cursor = decodeSearchCursor(isset($_POST['cursor']) ? $_POST['cursor'] : null);
    if ($cursor === false)
        refuseInvalidCursor();
}

$sendEmpty = function () use ($isPaged) {
    if ($isPaged)
        sendEmptyFlightPage();
    else
        echo json_encode(array());
    exit;
};

$departureAirports = knownAirports($database, $departures);
if ($departureAirports === array())
    $sendEmpty();

$filter = newScheduleFilter();
addScheduleCondition($filter, 's.depicao IN (' . sqlPlaceholders(count($departureAirports)) . ')', $departureAirports);
addRangeConditions($filter, $_POST);

$arrivals = isset($_POST['arrivalAirports']) ? $_POST['arrivalAirports'] : null;
if (is_array($arrivals) && $arrivals !== array()) {
    $arrivalAirports = knownAirports($database, $arrivals);
    if ($arrivalAirports === array())
        $sendEmpty();
    addScheduleCondition($filter, 's.arricao IN (' . sqlPlaceholders(count($arrivalAirports)) . ')', $arrivalAirports);
}

$aircraft = isset($_POST['aircraft']) ? $_POST['aircraft'] : null;
if (is_array($aircraft) && $aircraft !== array()) {
    $aircraftIds = array_values(array_map('intval', array_filter($aircraft, 'is_numeric')));
    if ($aircraftIds === array())
        $sendEmpty();
    addScheduleCondition($filter, sameAircraftNameSql(count($aircraftIds)), $aircraftIds);
}

$limit = searchPageLimit(isset($_POST['limit']) ? $_POST['limit'] : null);

if ($isPaged)
    sendFlightPage($database, $filter, $limit, $cursor);
else
    sendFlightsPerArrival($database, $filter, $limit, $perArrivalLimit);
