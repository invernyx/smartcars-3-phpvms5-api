<?php
require_once __DIR__ . '/../assets/units.php';

$query = 'SELECT p.pirepid as id,
p.submitdate as submitDate,
p.code as airlineCode,
p.flightnum as number,
p.route,
p.distance,
p.flighttype as flightType,
p.depicao as departureAirport,
p.arricao as arrivalAirport,
p.aircraft,
CASE
    WHEN p.accepted=0 THEN "Pending"
    WHEN p.accepted=1 THEN "Accepted"
    WHEN p.accepted=2 THEN "Rejected"
END AS status,
p.flighttime as flightTime,
p.landingrate as landingRate,
p.fuelused as fuelUsed,
d.score FROM ' . dbPrefix . 'pireps AS p
LEFT JOIN smartCARS3_PirepData AS d ON d.pirepID = p.pirepid
WHERE p.pilotid=:pilotid AND p.accepted IN (0, 1, 2)';
$parameters = array(':pilotid' => $pilotID);

$departureAirport = $_GET['departureAirport'] ?? null;
$arrivalAirport   = $_GET['arrivalAirport']   ?? null;
$startDate        = $_GET['startDate']        ?? null;
$endDate          = $_GET['endDate']          ?? null;
$status           = $_GET['status']           ?? null;
$aircraftFilter   = $_GET['aircraft']         ?? null;

// The utf8 connection cannot compare other text with phpVMS's latin1 airport columns.
define('PIREP_AIRPORT_FILTER_PATTERN', '/^[\x20-\x7E]+$/');

function assertAirportFilter($name, $value)
{
    assertData(array($name => $value), array($name => 'airport'));
    if (!is_string($value) || preg_match(PIREP_AIRPORT_FILTER_PATTERN, $value) !== 1)
        refuse(400, 'Invalid type for ' . $name . ' (expected `airport` [Raw Type: `string`])', 'invalid_request');
}

if ($departureAirport !== null && $departureAirport !== '') {
    assertAirportFilter('departureAirport', $departureAirport);
    $query .= ' AND p.depicao = :departureAirport';
    $parameters[':departureAirport'] = $departureAirport;
}

if ($arrivalAirport !== null && $arrivalAirport !== '') {
    assertAirportFilter('arrivalAirport', $arrivalAirport);
    $query .= ' AND p.arricao = :arrivalAirport';
    $parameters[':arrivalAirport'] = $arrivalAirport;
}

if ($startDate !== null && $startDate !== '') {
    assertData(['startDate' => $startDate], ['startDate' => 'date']);
    $query .= ' AND p.submitdate >= :startDate';
    $parameters[':startDate'] = $startDate;
}

if ($endDate !== null && $endDate !== '') {
    assertData(['endDate' => $endDate], ['endDate' => 'date']);
    $query .= ' AND p.submitdate <= DATE_ADD(:endDate, INTERVAL 1 DAY)';
    $parameters[':endDate'] = $endDate;
}

if ($status !== null && $status !== '') {
    assertData(['status' => $status], ['status' => 'status']);
    $query .= ' AND p.accepted = :status';
    switch (strtolower($status)) {
        case 'accepted':
            $parameters[':status'] = 1;
            break;
        case 'pending':
            $parameters[':status'] = 0;
            break;
        case 'rejected':
        case 'denied':
            $parameters[':status'] = 2;
            break;
        default:
            refuse(400, 'Invalid status value', 'invalid_request');
    }
}

if ($aircraftFilter !== null && $aircraftFilter !== '') {
    assertData(['aircraft' => $aircraftFilter], ['aircraft' => 'int']);
    $query .= ' AND p.aircraft = :aircraft';
    $parameters[':aircraft'] = $aircraftFilter;
}

$query .= ' ORDER BY p.submitdate DESC LIMIT 100';

$results = $database->fetch($query, $parameters);
if ($results === null)
    error(500, 'The PIREPs could not be read');
foreach($results as $index=>$result)
{
    // Correct datetime to digit
    $ft = (string)$result['flightTime'];
    $ft = str_replace(':', '.', trim($ft));
    // if no decimal add ".00"
    if (strpos($ft, '.') === false) {
        $ft .= '.00';
    }
    // Split
    list($hours, $minutesRaw) = explode('.', $ft);
    // calculate Minutes
    $minutes = floatval(round($minutesRaw / 60, 2));
    // save result
    $results[$index]['flightTime'] = intval($hours) + $minutes;
    
    // Correct submission date format
    $results[$index]['submitDate'] = date(DATE_RFC3339, strtotime($result['submitDate']));

    if(is_numeric($result['aircraft'])) {
        $results[$index]['aircraft'] = intval($result['aircraft']);
    }

    $results[$index]['distance'] = round(distanceToNm($result['distance']), 1);
    $score = intval($result['score']);
    $results[$index]['score'] = $score > 0 ? min($score, 100) : null;
}
echo(json_encode($results));
?>
