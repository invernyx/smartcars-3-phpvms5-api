<?php
require_once __DIR__ . '/../assets/http.php';
require_once __DIR__ . '/../assets/units.php';
require_once __DIR__ . '/../assets/config.php';

$aircrafts = $database->fetch('SELECT id, icao AS code, fullname, registration, maxpax AS maximumPassengers, maxcargo, minrank, ranklevel FROM ' . dbPrefix . 'aircraft WHERE enabled = 1 ORDER BY fullname');
if ($aircrafts === null)
    error(500, 'The aircraft could not be read');
$ranks = $database->fetch('SELECT rankid, `rank` FROM ' . dbPrefix . 'ranks');
if ($ranks === null)
    error(500, 'The aircraft could not be read');
$rankNames = array();
foreach ($ranks as $rank)
    $rankNames[intval($rank['rankid'])] = $rank['rank'];

$isRankRestricted = Config::Get('RESTRICT_AIRCRAFT_RANKS') === true;
$pilotRankLevel = intval($pilot['ranklevel']);
$isDetailedName = aircraftNameFormat() === 'detailed';

$answer = array();
foreach ($aircrafts as $aircraft) {
    $minimumRank = intval($aircraft['minrank']);
    if ($minimumRank === 0)
        $minimumRank = null;
    else if (isset($rankNames[$minimumRank]))
        $minimumRank = $rankNames[$minimumRank];
    else
        $minimumRank = $aircraft['minrank'];
    $answer[] = array(
        'id' => $aircraft['id'],
        'code' => $aircraft['code'],
        'name' => $isDetailedName ? $aircraft['fullname'] . ' (' . $aircraft['registration'] . ')' : $aircraft['fullname'],
        'serviceCeiling' => null,
        'registration' => $aircraft['registration'],
        'maximumPassengers' => $aircraft['maximumPassengers'],
        'maximumCargo' => isCargoInKilograms() ? cargoToLbs($aircraft['maxcargo']) : $aircraft['maxcargo'],
        'minimumRank' => $minimumRank,
        'restriction' => $isRankRestricted && intval($aircraft['ranklevel']) > $pilotRankLevel ? 'rank' : null,
    );
}
sendJsonWithEtag($answer);
