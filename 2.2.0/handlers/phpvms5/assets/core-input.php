<?php
// phpVMS 5 builds some of its queries by pasting a flight number or a route's waypoints between quotes without escaping them.

define('FLIGHT_NUMBER_PATTERN', '/\A[A-Za-z0-9-]+\z/');
define('FLIGHT_NUMBER_UNSAFE_CHARACTERS', '/[^A-Za-z0-9-]/');
define('ROUTE_WAYPOINT_PATTERN', '/\A[\x21-\x7E]+\z/');
define('ROUTE_WAYPOINT_FORBIDDEN_CHARACTERS', "'\"\\`");

function isFlightNumberText($number)
{
    return is_string($number) && preg_match(FLIGHT_NUMBER_PATTERN, $number) === 1;
}

function isRouteWaypoint($waypoint)
{
    return preg_match(ROUTE_WAYPOINT_PATTERN, $waypoint) === 1 && strpbrk($waypoint, ROUTE_WAYPOINT_FORBIDDEN_CHARACTERS) === false;
}

function coreSafeRoute(array $route, $flightLabel)
{
    $waypoints = array();
    $droppedCount = 0;
    foreach ($route as $entry) {
        if (!is_string($entry) && !is_int($entry) && !is_float($entry)) {
            $droppedCount++;
            continue;
        }
        foreach (preg_split('/\s+/', trim((string) $entry), -1, PREG_SPLIT_NO_EMPTY) as $waypoint) {
            if (isRouteWaypoint($waypoint))
                $waypoints[] = $waypoint;
            else
                $droppedCount++;
        }
    }
    if ($droppedCount > 0)
        error_log('smartCARS: ' . $flightLabel . ' is saved without ' . $droppedCount . ' route waypoints holding a character phpVMS cannot take safely (a quote, a double quote, a backslash, a backtick or a character outside printable ASCII)');
    return implode(' ', $waypoints);
}
