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
    // true: pilots can join the airline from smartCARS; needs tokens on.
    'registration' => false,
    // true: smartCARS can keep pilots signed in with tokens; false suspends the tokens already issued.
    'tokens' => true,
    // The airline code pilots who join from smartCARS get; empty: the site's only enabled airline.
    'registrationAirline' => '',
    // The hub ICAO pilots who join from smartCARS get; empty: the site's only hub.
    'registrationHub' => '',
    // true: the module installs each new release of itself when smartCARS says one is out; see the README.
    'autoUpdate' => false,
    // The script URL listed for the airline in smartCARS; empty: derived from SITE_URL and the module's folder.
    'scriptUrl' => '',
    'charter' => array(
        'pricePerPassenger' => 10,
        'pricePerPound' => 0.10,
    ),
);
