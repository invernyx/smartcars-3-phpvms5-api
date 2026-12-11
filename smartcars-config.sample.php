<?php
// smartCARS site settings. On first use the module copies this file to smartcars-config.php beside
// api.php; edit that copy, which module upgrades never overwrite.
return array(
    // plain: the aircraft's full name; detailed: the full name followed by its registration.
    'aircraftName' => 'plain',
    // true: pilots can divert a flight, which is then filed at the airport they landed at.
    'diversions' => true,
    // true: pilots can fly and file flights that are not on the schedule, paid like charters.
    'freeFlights' => false,
    'charter' => array(
        'pricePerPassenger' => 10,
        'pricePerPound' => 0.10,
    ),
);
