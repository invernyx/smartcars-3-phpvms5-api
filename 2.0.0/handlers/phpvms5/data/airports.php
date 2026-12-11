<?php
require_once __DIR__ . '/../assets/http.php';

$airports = $database->fetch('SELECT id,icao as code,name,lat as latitude,lng as longitude FROM ' . dbPrefix . 'airports');
if ($airports === null)
    error(500, 'The airports could not be read');
sendJsonWithEtag($airports);
