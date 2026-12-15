<?php
require_once __DIR__ . '/../assets/http.php';
require_once __DIR__ . '/../assets/placeholders.php';

$airports = $database->fetch('SELECT id,icao as code,name,lat as latitude,lng as longitude FROM ' . dbPrefix . 'airports WHERE icao <> ?', array(FREE_FLIGHT_AIRPORT));
if ($airports === null)
    error(500, 'The airports could not be read');
sendJsonWithEtag($airports);
