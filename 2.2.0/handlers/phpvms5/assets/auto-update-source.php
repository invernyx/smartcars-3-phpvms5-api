<?php
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/signed-requests.php';

define('AUTO_UPDATE_REPOSITORY', 'invernyx/smartcars-3-phpvms5-api');
define('AUTO_UPDATE_DEV_SOURCE_CONSTANT', 'SMARTCARS_DEV_RELEASE_SOURCE');
define('AUTO_UPDATE_ASSET_PREFIX', 'smartcars-phpvms5-api-');
define('AUTO_UPDATE_ASSET_URL_PREFIX', 'https://github.com/' . AUTO_UPDATE_REPOSITORY . '/releases/download/');
define('AUTO_UPDATE_USER_AGENT', 'smartcars-phpvms5-api');
// No leading zero: two spellings of one version would not compare as text.
define('AUTO_UPDATE_VERSION_PATTERN', '(?:0|[1-9][0-9]{0,3})\\.(?:0|[1-9][0-9]{0,3})\\.(?:0|[1-9][0-9]{0,3})');
define('AUTO_UPDATE_MAX_JSON_BYTES', 1048576);
define('AUTO_UPDATE_MAX_SOURCE_REDIRECTS', 5);
define('AUTO_UPDATE_CONNECT_TIMEOUT_SEC', 10);
define('AUTO_UPDATE_RELEASE_TIMEOUT_SEC', 10);
define('AUTO_UPDATE_COPY_CHUNK_BYTES', 65536);
const AUTO_UPDATE_REDIRECT_STATUSES = array(301, 302, 303, 307, 308);
const AUTO_UPDATE_SOURCE_DOMAINS = array('github.com', 'githubusercontent.com');

/**
 * A reason the update stopped, safe to record and to log: it never holds an address, a header or a body.
 */
class AutoUpdateFailure extends RuntimeException
{
}

/**
 * The scheme, host and port of an http or https address, null for anything else. Stricter than a browser:
 * an address two readers could take differently (user info, a backslash, a host that is not a plain name,
 * a query or a fragment right after the host) has no parts, so it is never fetched.
 */
function autoUpdateUrlParts($url)
{
    if (!is_string($url) || preg_match('/\A(https?):\/\/([A-Za-z0-9._-]+)(?::([0-9]{1,5}))?(?:\/[\x21-\x7e]*)?\z/', $url, $match) !== 1) {
        return null;
    }
    $port = isset($match[3]) && $match[3] !== '' ? intval($match[3]) : ($match[1] === 'https' ? 443 : 80);
    return array('scheme' => $match[1], 'host' => lowerAscii($match[2]), 'port' => $port);
}

// Only the dev site's local.config.php (dev/setup.sh) defines the constant, and only a dev site honours it:
// everywhere else the releases come from GitHub and nothing a site holds can name another source.
function autoUpdateDevSourceUrl()
{
    if (!isDevSite() || !defined(AUTO_UPDATE_DEV_SOURCE_CONSTANT)) {
        return null;
    }
    $url = constant(AUTO_UPDATE_DEV_SOURCE_CONSTANT);
    return autoUpdateUrlParts($url) === null ? null : $url;
}

function autoUpdateReleaseUrl()
{
    $devUrl = autoUpdateDevSourceUrl();
    return $devUrl !== null ? $devUrl : 'https://api.github.com/repos/' . AUTO_UPDATE_REPOSITORY . '/releases/latest';
}

function isAutoUpdateSourceUrl($url)
{
    $parts = autoUpdateUrlParts($url);
    if ($parts === null) {
        return false;
    }
    if ($parts['scheme'] === 'https' && $parts['port'] === 443) {
        foreach (AUTO_UPDATE_SOURCE_DOMAINS as $domain) {
            if ($parts['host'] === $domain || substr($parts['host'], -strlen($domain) - 1) === '.' . $domain) {
                return true;
            }
        }
    }
    $devUrl = autoUpdateDevSourceUrl();
    return $devUrl !== null && autoUpdateUrlParts($devUrl) === $parts;
}

// The host rule alone would let a release name an archive anywhere on github.com: the first address must be
// one of the module's own release assets, the redirects from it then follow the host rule.
function isAutoUpdateAssetUrl($url, $redirects = 0)
{
    if ($redirects > 0) {
        return isAutoUpdateSourceUrl($url);
    }
    $devUrl = autoUpdateDevSourceUrl();
    if ($devUrl !== null && autoUpdateUrlParts($devUrl) === autoUpdateUrlParts($url)) {
        return true;
    }
    $prefixLength = strlen(AUTO_UPDATE_ASSET_URL_PREFIX);
    if (!is_string($url) || substr($url, 0, $prefixLength) !== AUTO_UPDATE_ASSET_URL_PREFIX || !isAutoUpdateSourceUrl($url)) {
        return false;
    }
    // The tag and the file name: a dot segment would be resolved by the client to another path.
    return preg_match('/\A(?!\.\.?\/)[A-Za-z0-9._-]+\/(?!\.\.?\z)[A-Za-z0-9._-]+\z/', substr($url, $prefixLength)) === 1;
}

function autoUpdateRedirectTarget($url, $location)
{
    if (preg_match('/\Ahttps?:\/\//', $location) === 1) {
        return $location;
    }
    if (preg_match('/\A\/(?!\/)/', $location) === 1 && preg_match('/\Ahttps?:\/\/[^\/?#]+/', $url, $origin) === 1) {
        return $origin[0] . $location;
    }
    return null;
}

function autoUpdateCurlRequest($url, array $headers, $timeoutSec, $maxBytes, $sink)
{
    $location = null;
    $received = 0;
    $isTooLarge = false;
    $curl = curl_init();
    curl_setopt_array($curl, array(
        CURLOPT_URL => $url,
        CURLOPT_HTTPHEADER => $headers,
        CURLOPT_USERAGENT => AUTO_UPDATE_USER_AGENT,
        CURLOPT_FOLLOWLOCATION => false,
        CURLOPT_PROTOCOLS => CURLPROTO_HTTP | CURLPROTO_HTTPS,
        CURLOPT_SSL_VERIFYPEER => true,
        CURLOPT_SSL_VERIFYHOST => 2,
        CURLOPT_CONNECTTIMEOUT => min(AUTO_UPDATE_CONNECT_TIMEOUT_SEC, $timeoutSec),
        CURLOPT_TIMEOUT => $timeoutSec,
        CURLOPT_NOSIGNAL => true,
        CURLOPT_HEADERFUNCTION => function ($curl, $line) use (&$location) {
            if (preg_match('/\ALocation:\s*(.*?)\s*\z/i', $line, $match) === 1) {
                $location = $match[1];
            }
            return strlen($line);
        },
        CURLOPT_WRITEFUNCTION => function ($curl, $chunk) use ($sink, $maxBytes, &$received, &$isTooLarge) {
            $received += strlen($chunk);
            if ($received > $maxBytes) {
                $isTooLarge = true;
                return 0;
            }
            return fwrite($sink, $chunk);
        },
    ));
    $isDone = curl_exec($curl);
    $errorNumber = curl_errno($curl);
    $status = intval(curl_getinfo($curl, CURLINFO_HTTP_CODE));
    curl_close($curl);
    if ($isTooLarge) {
        throw new AutoUpdateFailure('the answer is larger than ' . $maxBytes . ' bytes');
    }
    if ($isDone === false) {
        // The number only: curl's message can name the address.
        throw new AutoUpdateFailure('the request failed (curl error ' . $errorNumber . ')');
    }
    return array('status' => $status, 'location' => $location);
}

function autoUpdateStreamRequest($url, array $headers, $timeoutSec, $maxBytes, $sink)
{
    $context = stream_context_create(array(
        'http' => array(
            'method' => 'GET',
            'header' => implode("\r\n", $headers) . "\r\nUser-Agent: " . AUTO_UPDATE_USER_AGENT . "\r\nConnection: close\r\n",
            'timeout' => $timeoutSec,
            'follow_location' => 0,
            'ignore_errors' => true,
        ),
        'ssl' => array('verify_peer' => true, 'verify_peer_name' => true, 'allow_self_signed' => false),
    ));
    // @: a failed connection warns with the address in its text; the false it answers is handled.
    $source = @fopen($url, 'rb', false, $context);
    if ($source === false) {
        throw new AutoUpdateFailure('the request failed');
    }
    try {
        $status = 0;
        $location = null;
        $meta = stream_get_meta_data($source);
        foreach (isset($meta['wrapper_data']) && is_array($meta['wrapper_data']) ? $meta['wrapper_data'] : array() as $line) {
            if (preg_match('/\AHTTP\/[0-9.]+\s+([0-9]{3})/', $line, $match) === 1) {
                $status = intval($match[1]);
                $location = null;
            } else if (preg_match('/\ALocation:\s*(.*?)\s*\z/i', $line, $match) === 1) {
                $location = $match[1];
            }
        }
        $deadline = microtime(true) + $timeoutSec;
        $received = 0;
        while (!feof($source)) {
            $chunk = fread($source, AUTO_UPDATE_COPY_CHUNK_BYTES);
            $meta = stream_get_meta_data($source);
            if ($chunk === false || !empty($meta['timed_out']) || microtime(true) > $deadline) {
                throw new AutoUpdateFailure('the request failed');
            }
            $received += strlen($chunk);
            if ($received > $maxBytes) {
                throw new AutoUpdateFailure('the answer is larger than ' . $maxBytes . ' bytes');
            }
            if (fwrite($sink, $chunk) !== strlen($chunk)) {
                throw new AutoUpdateFailure('the answer could not be written');
            }
        }
    } finally {
        fclose($source);
    }
    return array('status' => $status, 'location' => $location);
}

// The arguments stand in for what this PHP has.
function autoUpdateHttpClient($hasCurl = null, $allowsUrlFopen = null)
{
    if ($hasCurl === null ? function_exists('curl_init') : $hasCurl) {
        return 'curl';
    }
    return ($allowsUrlFopen === null ? (bool) ini_get('allow_url_fopen') : $allowsUrlFopen) ? 'streams' : null;
}

/**
 * One GET, following redirects itself so that every address on the way passes $isUrlAllowed (given the
 * address and the number of redirects so far) before it is asked. The body goes to $sinkPath, or into the
 * answer when that is null. TLS is always verified.
 * $client picks curl or PHP streams; null takes curl where it is installed. $extraHeaders are whole header lines.
 */
function autoUpdateHttpGet($url, $accept, $timeoutSec, $maxBytes, $sinkPath, callable $isUrlAllowed, $maxRedirects, $client = null, array $extraHeaders = array())
{
    $headers = array_merge(array('Accept: ' . $accept), $extraHeaders);
    if ($client === null) {
        $client = autoUpdateHttpClient();
    }
    if ($client === null) {
        throw new AutoUpdateFailure('PHP has neither curl nor allow_url_fopen');
    }
    for ($redirects = 0; ; $redirects++) {
        if (!$isUrlAllowed($url, $redirects)) {
            throw new AutoUpdateFailure($redirects === 0 ? 'the address is not allowed' : 'redirected to an address that is not allowed');
        }
        // @: the false it answers is handled.
        $sink = $sinkPath === null ? fopen('php://temp', 'w+b') : @fopen($sinkPath, 'wb');
        if ($sink === false) {
            throw new AutoUpdateFailure('the answer could not be written');
        }
        try {
            $answer = $client === 'curl'
                ? autoUpdateCurlRequest($url, $headers, $timeoutSec, $maxBytes, $sink)
                : autoUpdateStreamRequest($url, $headers, $timeoutSec, $maxBytes, $sink);
            $answer['body'] = null;
            if ($sinkPath === null) {
                rewind($sink);
                $answer['body'] = (string) stream_get_contents($sink);
            }
        } finally {
            fclose($sink);
        }
        if (!in_array($answer['status'], AUTO_UPDATE_REDIRECT_STATUSES, true) || $answer['location'] === null) {
            return $answer;
        }
        if ($redirects >= $maxRedirects) {
            throw new AutoUpdateFailure('too many redirects');
        }
        $url = autoUpdateRedirectTarget($url, $answer['location']);
        if ($url === null) {
            throw new AutoUpdateFailure('redirected to an address that is not allowed');
        }
    }
}

function autoUpdateTagVersion($tag)
{
    return is_string($tag) && preg_match('/\Av?(' . AUTO_UPDATE_VERSION_PATTERN . ')\z/', $tag, $match) === 1 ? $match[1] : null;
}

function autoUpdateAssetName($version)
{
    return AUTO_UPDATE_ASSET_PREFIX . $version . '.zip';
}

function autoUpdateLatestRelease()
{
    $answer = autoUpdateHttpGet(autoUpdateReleaseUrl(), 'application/vnd.github+json', AUTO_UPDATE_RELEASE_TIMEOUT_SEC, AUTO_UPDATE_MAX_JSON_BYTES, null, 'isAutoUpdateSourceUrl', AUTO_UPDATE_MAX_SOURCE_REDIRECTS);
    if ($answer['status'] === 404) {
        return null;
    }
    if ($answer['status'] !== 200) {
        throw new AutoUpdateFailure('GitHub answered ' . $answer['status']);
    }
    $release = json_decode($answer['body'], true);
    if (!is_array($release) || !isset($release['tag_name']) || !is_string($release['tag_name'])) {
        throw new AutoUpdateFailure('the latest release could not be read');
    }
    if (!empty($release['draft']) || !empty($release['prerelease'])) {
        throw new AutoUpdateFailure('the latest release is a draft or a prerelease');
    }
    $version = autoUpdateTagVersion($release['tag_name']);
    if ($version === null) {
        throw new AutoUpdateFailure('the latest release is not named after a version');
    }
    $assetUrl = null;
    foreach (isset($release['assets']) && is_array($release['assets']) ? $release['assets'] : array() as $asset) {
        if (is_array($asset) && isset($asset['name'], $asset['browser_download_url']) && $asset['name'] === autoUpdateAssetName($version) && is_string($asset['browser_download_url'])) {
            $assetUrl = $asset['browser_download_url'];
            break;
        }
    }
    return array('version' => $version, 'assetUrl' => $assetUrl);
}
