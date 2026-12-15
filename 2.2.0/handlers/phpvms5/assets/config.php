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
        placeSampleConfig($samplePath, $sitePath);
    }
    $site = file_exists($sitePath) ? include $sitePath : array();
    $config = array_replace_recursive($sample, is_array($site) ? $site : array());
    return $config;
}

/**
 * Copies the sample next to the site file and links it into place, so a request never includes a copy
 * cut short (a full disk, another request copying at the same time). Where link() works, a site file written
 * meanwhile is never replaced.
 */
function placeSampleConfig($samplePath, $sitePath)
{
    $temporaryPath = $sitePath . '.' . bin2hex(random_bytes(8)) . '.tmp';
    $isCopied = @copy($samplePath, $temporaryPath);
    clearstatcache(true, $temporaryPath);
    if ($isCopied && @filesize($temporaryPath) === @filesize($samplePath))
        placeWithoutReplacing($temporaryPath, $sitePath);
    clearstatcache(true, $temporaryPath);
    if (file_exists($temporaryPath) && !@unlink($temporaryPath))
        error_log('smartCARS: the temporary copy ' . $temporaryPath . ' of the sample config could not be deleted');
}

// link() fails when the destination exists, where rename() replaces it. A host where link() is disabled or the
// file system has no hard links falls back to rename(), which leaves a window between its check and the rename.
function placeWithoutReplacing($temporaryPath, $destinationPath)
{
    if (function_exists('link') && @link($temporaryPath, $destinationPath))
        return true;
    clearstatcache(true, $destinationPath);
    return !file_exists($destinationPath) && @rename($temporaryPath, $destinationPath);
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
