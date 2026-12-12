<?php
function moduleConfig()
{
    static $config = null;
    if ($config !== null) {
        return $config;
    }
    $root = dirname(__DIR__, 4);
    $sitePath = $root . '/smartcars-config.php';
    $samplePath = $root . '/smartcars-config.sample.php';
    $sample = file_exists($samplePath) ? include $samplePath : array();
    if (!is_array($sample)) {
        $sample = array();
    }
    // A read-only module folder (or a failed copy) is not an error: the sample's values apply.
    if (!file_exists($sitePath) && file_exists($samplePath) && is_writable($root)) {
        @copy($samplePath, $sitePath);
    }
    $site = file_exists($sitePath) ? include $sitePath : array();
    $config = array_replace_recursive($sample, is_array($site) ? $site : array());
    return $config;
}

// Only the dev site's local.config.php (dev/setup.sh) defines the constant: a test key file left on, or
// copied to, a live site is never trusted.
function isDevSite()
{
    return defined('SMARTCARS_DEV_SITE') && SMARTCARS_DEV_SITE === true;
}

function aircraftNameFormat()
{
    $config = moduleConfig();
    $format = isset($config['aircraftName']) ? $config['aircraftName'] : 'plain';
    return $format === 'detailed' ? 'detailed' : 'plain';
}

function diversionsEnabled()
{
    $config = moduleConfig();
    return !isset($config['diversions']) || (bool) $config['diversions'];
}

function freeFlightsEnabled()
{
    $config = moduleConfig();
    return isset($config['freeFlights']) && (bool) $config['freeFlights'];
}

function registrationEnabled()
{
    $config = moduleConfig();
    return isset($config['registration']) && $config['registration'] === true;
}

function tokensEnabled()
{
    $config = moduleConfig();
    return !array_key_exists('tokens', $config) || $config['tokens'] === true;
}

function autoUpdateEnabled()
{
    $config = moduleConfig();
    return isset($config['autoUpdate']) && $config['autoUpdate'] === true;
}

function moduleStringSetting($name)
{
    $config = moduleConfig();
    return isset($config[$name]) && is_string($config[$name]) ? trim($config[$name]) : '';
}

function registrationAirlineSetting()
{
    return moduleStringSetting('registrationAirline');
}

function registrationHubSetting()
{
    return moduleStringSetting('registrationHub');
}

function scriptUrlSetting()
{
    return moduleStringSetting('scriptUrl');
}
