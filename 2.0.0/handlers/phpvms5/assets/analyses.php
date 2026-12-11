<?php
require_once __DIR__ . '/analysis-key.php';

define('ANALYSIS_SIGNATURE_PREFIX', 'smartcars-analysis-v1.');
define('ANALYSIS_PAYLOAD_VERSION', 1);
define('ANALYSIS_KIND_LANDING', 'landing');
define('ANALYSIS_KIND_TAKEOFF', 'takeoff');
define('ANALYSIS_AIRLINE_PILOT', 'airline');
define('ANALYSIS_SEARCH_LIMIT', 100);
define('ANALYSIS_FORMAT_VERSION_MAX', 32767);
define('ANALYSIS_PIREP_ID_MAX', 2147483647);
// Every value below the limits fits DECIMAL(8,2) and DECIMAL(5,2).
define('ANALYSIS_TOUCHDOWN_RATE_LIMIT', 1000000);
define('ANALYSIS_FLIGHT_SCORE_LIMIT', 1000);
define('ANALYSIS_LANDING_GRADE_MAX_LENGTH', 32);
define('ANALYSIS_SUMMARY_DECIMALS', 2);
// Unicode stays escaped, so the stored text is ASCII and fits a latin1 table.
define('ANALYSIS_JSON_FLAGS', JSON_PRESERVE_ZERO_FRACTION | JSON_UNESCAPED_SLASHES);
define('ANALYSIS_TEST_KEY_FILE', 'smartcars-analysis-test-key.pem');

function analysisJsonParts()
{
    return array(
        'landingAnalysis' => 'landingAnalysis',
        'flightScore' => 'flightScoreData',
        'approachTrail' => 'approachTrail',
        'takeoffAnalysis' => 'takeoffAnalysis',
        'takeoffTrail' => 'takeoffTrail',
        'debrief' => 'debrief',
    );
}

function analysisSignedParts()
{
    return array(
        'signedLandingAnalysis' => array(
            'kind' => ANALYSIS_KIND_LANDING,
            'analysis' => 'landingAnalysis',
            'signed' => 'signedLandingAnalysis',
            'verified' => 'landingVerified',
        ),
        'signedTakeoffAnalysis' => array(
            'kind' => ANALYSIS_KIND_TAKEOFF,
            'analysis' => 'takeoffAnalysis',
            'signed' => 'signedTakeoffAnalysis',
            'verified' => 'takeoffVerified',
        ),
    );
}

// The dev site mounts a test key beside smartcars-config.php. The release archive never holds one
// (dev/build-release.sh refuses an archive with a .pem) and the module writes no file there but
// smartcars-config.php, so no request can add a key: whoever can write this file can already run PHP.
function analysisPublicKeys()
{
    $keys = ANALYSIS_PUBLIC_KEYS;
    $testKeyPath = dirname(__DIR__, 4) . '/' . ANALYSIS_TEST_KEY_FILE;
    if (is_file($testKeyPath)) {
        $pem = file_get_contents($testKeyPath);
        if (is_string($pem) && $pem !== '') {
            error_log('smartCARS: the analysis test key ' . ANALYSIS_TEST_KEY_FILE . ' is trusted; remove it from a live site');
            $keys[] = $pem;
        }
    }
    return $keys;
}

function parseAnalysisPirepId($value)
{
    if (is_int($value)) {
        return $value > 0 && $value <= ANALYSIS_PIREP_ID_MAX ? $value : null;
    }
    if (is_string($value) && preg_match('/^[1-9][0-9]{0,9}$/', $value) === 1 && intval($value) <= ANALYSIS_PIREP_ID_MAX) {
        return intval($value);
    }
    return null;
}

function analysisSignatureVerifies($message, $signatureBase64, array $publicKeys)
{
    $signature = base64_decode($signatureBase64, true);
    if ($signature === false) {
        return false;
    }
    foreach ($publicKeys as $pem) {
        // @: an unparsable key is skipped; its warning would otherwise reach the answer on a site that shows errors.
        $key = @openssl_pkey_get_public($pem);
        if ($key === false) {
            continue;
        }
        if (openssl_verify($message, $signature, $key, OPENSSL_ALGO_SHA256) === 1) {
            return true;
        }
    }
    return false;
}

function analysisReadResult($signed, $analysis, $reason, $detail = null)
{
    return array('signed' => $signed, 'analysis' => $analysis, 'reason' => $reason, 'detail' => $detail);
}

/**
 * Reads a take-off or landing analysis smartCARS signed. A verified payload proves that smartCARS
 * computed this analysis for this kind and tracking id and that it had not been altered when it was
 * uploaded; the check runs once, at upload, and does not cover later edits to the database. Its
 * community id is not checked: the module does not know its own TFDi community id.
 *
 * analysis is not null only when every check passed; reason is the first check that failed, null when
 * verified or when no part was sent; detail is the class of what was thrown when reason is error.
 */
function readSignedAnalysis($signed, $kind, $trackingId, $pilotId, array $publicKeys)
{
    if ($signed === null) {
        return analysisReadResult(null, null, null);
    }

    $payload = is_object($signed) && isset($signed->payload) ? $signed->payload : null;
    $signature = is_object($signed) && isset($signed->signature) ? $signed->signature : null;
    if (!is_string($payload) || $payload === '' || !is_string($signature) || $signature === '') {
        return analysisReadResult(null, null, 'envelope');
    }
    $envelope = array('payload' => $payload, 'signature' => $signature);

    if (!function_exists('openssl_verify')) {
        return analysisReadResult($envelope, null, 'error', 'OpenSSL unavailable');
    }

    try {
        // The text exactly as received: re-serializing it would not reproduce the signed bytes.
        if (!analysisSignatureVerifies(ANALYSIS_SIGNATURE_PREFIX . $payload, $signature, $publicKeys)) {
            return analysisReadResult($envelope, null, 'signature');
        }

        $decoded = json_decode($payload);
        if (!is_object($decoded)) {
            return analysisReadResult($envelope, null, 'payload');
        }

        $version = isset($decoded->version) ? $decoded->version : null;
        if (!is_int($version) || $version !== ANALYSIS_PAYLOAD_VERSION) {
            return analysisReadResult($envelope, null, 'version');
        }

        $payloadKind = isset($decoded->kind) ? $decoded->kind : null;
        if (!is_string($payloadKind) || $payloadKind !== $kind) {
            return analysisReadResult($envelope, null, 'kind');
        }

        // The tracking id stored at filing, compared byte for byte; a PIREP without one never verifies.
        $payloadTrackingId = isset($decoded->trackingId) ? $decoded->trackingId : null;
        if (!is_string($payloadTrackingId) || !is_string($trackingId) || $payloadTrackingId !== $trackingId) {
            return analysisReadResult($envelope, null, 'tracking_id');
        }

        // A pilot of any other kind (a TFDi account) has an id this backend cannot map to its pilots.
        $pilot = isset($decoded->pilot) ? $decoded->pilot : null;
        if (is_object($pilot) && isset($pilot->kind) && $pilot->kind === ANALYSIS_AIRLINE_PILOT) {
            $payloadPilotId = isset($pilot->id) ? $pilot->id : null;
            if (!is_int($payloadPilotId) || $payloadPilotId !== $pilotId) {
                return analysisReadResult($envelope, null, 'pilot');
            }
        }

        $analysis = isset($decoded->analysis) ? $decoded->analysis : null;
        if (!is_object($analysis)) {
            return analysisReadResult($envelope, null, 'empty');
        }

        return analysisReadResult($envelope, $analysis, null);
    } catch (Throwable $e) {
        // The class only: a message could quote the payload.
        return analysisReadResult($envelope, null, 'error', get_class($e));
    }
}

function analysisValueAt($value, array $path)
{
    foreach ($path as $key) {
        if (!is_object($value) || !isset($value->{$key})) {
            return null;
        }
        $value = $value->{$key};
    }
    return $value;
}

// Rounded to the column's scale before the comparison, so a value that passes cannot round up to the limit in the database.
function analysisSummaryNumber($value, $limit)
{
    if (!is_int($value) && !(is_float($value) && is_finite($value))) {
        return null;
    }
    $rounded = round($value, ANALYSIS_SUMMARY_DECIMALS);
    return abs($rounded) < $limit ? $rounded : null;
}

// Printable ASCII only: the table may be latin1, where other text could be cut or refused.
function analysisSummaryText($value, $maxLength)
{
    return is_string($value) && strlen($value) <= $maxLength && preg_match('/^[\x20-\x7E]*$/', $value) === 1 ? $value : null;
}
