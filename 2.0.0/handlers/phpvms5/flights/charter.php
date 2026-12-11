<?php
if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
    exit;
}
require_once __DIR__ . '/../assets/bids.php';
require_once __DIR__ . '/../assets/config.php';
require_once __DIR__ . '/../assets/units.php';

// TODO: Rank/aircraft restriction applied here
assertData($_POST, array(
    'number' => 'string',
    'departure' => 'airport',
    'arrival' => 'airport',
    'route' => 'array',
    'aircraft' => 'int',
    'cruise' => 'int',
    'type' => 'string',
    'departureTime' => 'string',
    'arrivalTime' => 'string'
));

switch($_POST['type']) {
    case 'P':
    case 'C':
        break;
    default:
        refuse(400, 'Invalid type for type (expected `C` or `P` [Raw Type: `string`])', 'invalid_request');
}

function coordinatesToNM($latitudeFrom, $longitudeFrom, $latitudeTo, $longitudeTo, $earthRadius = 3443.92)
{
    // convert from degrees to radians
    $latFrom = deg2rad($latitudeFrom);
    $lonFrom = deg2rad($longitudeFrom);
    $latTo = deg2rad($latitudeTo);
    $lonTo = deg2rad($longitudeTo);
  
    $latDelta = $latTo - $latFrom;
    $lonDelta = $lonTo - $lonFrom;
  
    $angle = 2 * asin(sqrt(pow(sin($latDelta / 2), 2) + cos($latFrom) * cos($latTo) * pow(sin($lonDelta / 2), 2)));
    return $angle * $earthRadius;
}

$number = $_POST['number'];
$flightNumber = $number;
$airline = array();
if(preg_match('/^[A-Za-z]{3}/', $number) && strlen($number) > 3)
{
    $flightNumber = substr($number, 3);
    $airline = fetchBidRows($database, 'SELECT code FROM ' . dbPrefix . 'airlines WHERE code = ? AND enabled = 1', array(substr($number, 0, 3)));
}
if($airline === array())
    $airline = fetchBidRows($database, 'SELECT code FROM ' . dbPrefix . 'airlines WHERE enabled = 1 ORDER BY id ASC LIMIT 1', array());
if($airline === array())
    refuse(422, 'No airline is available for charter flights', 'invalid_request');
$code = $airline[0]['code'];

$departure = fetchBidRows($database, 'SELECT lat, lng FROM ' . dbPrefix . 'airports WHERE icao = ?', array($_POST['departure']));
if($departure === array())
    refuse(422, 'Airport ' . $_POST['departure'] . ' not found', 'unknown_airport');
$arrival = fetchBidRows($database, 'SELECT lat, lng FROM ' . dbPrefix . 'airports WHERE icao = ?', array($_POST['arrival']));
if($arrival === array())
    refuse(422, 'Airport ' . $_POST['arrival'] . ' not found', 'unknown_airport');

requireEnabledAircraft($database, intval($_POST['aircraft']), 422);

$departure = $departure[0];
$arrival = $arrival[0];

$distance = coordinatesToNM($departure['lat'], $departure['lng'], $arrival['lat'], $arrival['lng']);
$charterPrices = moduleConfig()['charter'];
$price = $_POST['type'] === 'P' ? $charterPrices['pricePerPassenger'] : $charterPrices['pricePerPound'];

$depTime = strtotime($_POST['departureTime']);
$arrTime = strtotime($_POST['arrivalTime']);

// If arrival is earlier than departure, assume it's the next day
// and add 24 hours (86400 seconds) to the arrival timestamp.
if ($arrTime < $depTime) {
    $arrTime += 86400;
}

$duration = ($arrTime - $depTime) / 3600;

$hours = floor($duration);
$minutes = ($duration - $hours) * 0.6;

$isInserted = $database->execute('INSERT INTO ' . dbPrefix . 'schedules
(code,
flightnum,
depicao,
arricao,
route,
route_details,
aircraft,
flightlevel,
distance,
deptime,
arrtime,
flighttime,
price,
flighttype,
timesflown,
notes,
enabled) VALUES
(:code, :number, :dep, :arr, :route, "", :aircraft, :level, :distance, :deptime, :arrtime, :flighttime, :price, :type, 0, "smartCARS Charter Flight", 0)',
array(
    'code' => $code,
    'number' => $flightNumber,
    'dep' => $_POST['departure'],
    'arr' => $_POST['arrival'],
    'route' => implode(' ', $_POST['route']),
    'aircraft' => $_POST['aircraft'],
    'level' => $_POST['cruise'],
    'distance' => nmToVaDistance($distance),
    'price' => $price,
    'type' => $_POST['type'],
    'deptime' => $_POST['departureTime'],
    'arrtime' => $_POST['arrivalTime'],
    'flighttime' => floatval($hours + $minutes)
));

if($isInserted !== true)
    error(500, 'The charter flight could not be saved');
$scheduleID = intval($database->getLastInsertID('id'));

$bidID = addBidLikeWebsite($database, $pilotID, $scheduleID);
if(is_array($bidID))
{
    $database->execute('DELETE FROM ' . dbPrefix . 'schedules WHERE id = ?', array($scheduleID));
    refuse($bidID[0], $bidID[1], $bidID[2]);
}
echo(json_encode(array('bidID'=>$bidID)));
?>
