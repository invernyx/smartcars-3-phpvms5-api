<?php
function routeCapabilityMap()
{
    return array(
        '' => array('flight-phases'),
        'flights/search/arrivals' => array('arrival-search'),
        'flights/destinations' => array('flight-destinations', 'destination-routes'),
    );
}

function moduleCapabilities()
{
    $capabilities = array();
    foreach (routeCapabilityMap() as $routeCapabilities)
        $capabilities = array_merge($capabilities, $routeCapabilities);
    $capabilities = array_values(array_unique($capabilities));
    sort($capabilities);
    return $capabilities;
}

function routeCapabilities($route)
{
    $map = routeCapabilityMap();
    return isset($map[$route]) ? $map[$route] : array();
}
