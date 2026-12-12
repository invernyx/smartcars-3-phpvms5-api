<?php
require_once(__DIR__ . '/config.php');

function routeCapabilityMap()
{
    return array(
        '' => array('flight-phases'),
        'flights/search/arrivals' => array('arrival-search'),
        'flights/destinations' => array('flight-destinations', 'destination-routes'),
        'flights/divert' => array('divert'),
        'flights/free/start' => array('free-flights'),
        'pireps/analyses' => array('flight-analyses', 'verified-analyses'),
        'pireps/analyses/search' => array('flight-analyses', 'verified-analyses'),
    );
}

function isCapabilityOn($capability)
{
    switch ($capability) {
        case 'divert':
            return diversionsEnabled();
        case 'free-flights':
            return freeFlightsEnabled();
        case 'verified-analyses':
            // Without OpenSSL every signed analysis is stored unverified.
            return function_exists('openssl_verify');
        default:
            return true;
    }
}

function moduleCapabilities()
{
    $capabilities = array();
    foreach (array_keys(routeCapabilityMap()) as $route)
        $capabilities = array_merge($capabilities, routeCapabilities($route));
    $capabilities = array_values(array_unique($capabilities));
    sort($capabilities);
    return $capabilities;
}

function routeCapabilities($route)
{
    $map = routeCapabilityMap();
    if (!isset($map[$route]))
        return array();
    return array_values(array_filter($map[$route], 'isCapabilityOn'));
}
