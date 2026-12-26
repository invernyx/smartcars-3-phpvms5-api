<?php
require_once(__DIR__ . '/config.php');
require_once(__DIR__ . '/signed-requests.php');
require_once(__DIR__ . '/auto-update.php');

function routeCapabilityMap()
{
    return array(
        '' => array('auto-update', 'flight-phases', 'smartcars-register', 'smartcars-tokens'),
        'auto-update' => array('auto-update'),
        'flights/search/arrivals' => array('arrival-search'),
        'flights/destinations' => array('flight-destinations', 'destination-routes'),
        'flights/divert' => array('divert'),
        'flights/free/start' => array('free-flights'),
        'flights/update/batch' => array('flight-update-batch'),
        'pireps/analyses' => array('flight-analyses', 'verified-analyses'),
        'pireps/analyses/search' => array('flight-analyses', 'verified-analyses'),
        'smartcars/register' => array('smartcars-register'),
        'smartcars/token' => array('smartcars-tokens'),
    );
}

function isCapabilityOn($capability)
{
    switch ($capability) {
        case 'auto-update':
            return canAutoUpdate();
        case 'divert':
            return diversionsEnabled();
        case 'free-flights':
            return freeFlightsEnabled();
        case 'smartcars-tokens':
            return tokensEnabled() && canVerifySignedRequests();
        case 'smartcars-register':
            return registrationEnabled() && tokensEnabled() && canVerifySignedRequests();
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
