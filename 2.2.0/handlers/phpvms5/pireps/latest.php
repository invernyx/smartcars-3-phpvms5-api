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
WHERE p.pilotid=:pilotid AND p.accepted IN (0, 1, 2) ORDER BY p.submitdate DESC LIMIT 1';
$parameters = array(':pilotid' => $pilotID);
$results = $database->fetch($query, $parameters);
if ($results === null)
    error(500, 'The PIREPs could not be read');

foreach($results as $index=>$result)
{
    // Correct datetime to digit
    $flightTime = explode('.', $result['flightTime']);
    $flightTime = intval($flightTime[0]) + floatval(round($flightTime[1] / 60, 2));
    $results[$index]['flightTime'] = $flightTime;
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