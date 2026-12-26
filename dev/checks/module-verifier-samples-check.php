<?php
// Dev site only: runs the samples Convex wrote (infra/convex's module-verifier:samples) through the module's
// analysis verifier, which must answer what each sample expects, and through its nudge verifier, which must
// accept the sample nudge with the sample key only and refuse every analysis signature. It also answers the
// version installedModuleVersion reads from api.php, which the check compares with the version GET / serves.

const SAMPLES_FILE = '/var/www/module-verifier-samples/samples.json';
const MODULE_DIR = '/var/www/html/smartcars';
const NUDGE_CASE = 'nudge';
const ANALYSIS_PREFIX = 'smartcars-analysis-v1';

function moduleVersion()
{
    $version = isset($_GET['v']) && is_string($_GET['v']) ? $_GET['v'] : '';
    return preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $version) === 1 ? $version : null;
}

function nudgeParts($case)
{
    $signed = $case->signed;
    if (!is_object($signed) || !isset($signed->payload, $signed->signature) || !is_string($signed->payload) || !is_string($signed->signature)) {
        return null;
    }
    if ($case->name === NUDGE_CASE) {
        $dot = strpos($signed->payload, '.');
        return array(substr($signed->payload, 0, $dot), substr($signed->payload, $dot + 1), $signed->signature);
    }
    return array(ANALYSIS_PREFIX, $signed->payload, $signed->signature);
}

header('Content-Type: application/json');
$version = moduleVersion();
$samples = json_decode((string) @file_get_contents(SAMPLES_FILE));
if ($version === null || !is_object($samples)) {
    http_response_code(500);
    echo json_encode(array('error' => 'no version given or no samples at ' . SAMPLES_FILE));
    exit;
}
require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/auto-update.php';

$failures = array();
$nudgesVerified = 0;
foreach ($samples->cases as $case) {
    $keys = $case->shouldUseBundledKeys ? ANALYSIS_PUBLIC_KEYS : array($samples->publicKeyPem);
    $result = readSignedAnalysis($case->signed, $case->kind, $case->pirepId, $case->pilotId, $keys);
    if (($result['analysis'] !== null) !== $case->expected->isVerified) {
        $failures[] = $case->name . ': verified ' . json_encode($result['analysis'] !== null);
    }
    if ($result['reason'] !== $case->expected->reason) {
        $failures[] = $case->name . ': reason ' . json_encode($result['reason']);
    }
    if (($result['signed'] !== null) !== $case->expected->isStored) {
        $failures[] = $case->name . ': stored ' . json_encode($result['signed'] !== null);
    }

    $parts = nudgeParts($case);
    if ($parts === null) {
        continue;
    }
    $isNudgeExpected = $case->name === NUDGE_CASE && !$case->shouldUseBundledKeys;
    $isNudgeVerified = nudgeSignatureVerifies($parts[0], $parts[1], $parts[2], $keys);
    if ($isNudgeVerified !== $isNudgeExpected) {
        $failures[] = $case->name . ': as a nudge verified ' . json_encode($isNudgeVerified);
    }
    if ($isNudgeVerified) {
        $nudgesVerified++;
    }
    if ($case->name === NUDGE_CASE) {
        if (nudgeSignatureVerifies($parts[0], $parts[1], $parts[2], ANALYSIS_PUBLIC_KEYS)) {
            $failures[] = 'nudge: verified with the bundled keys';
        }
        if (nudgeSignatureVerifies($parts[0], $parts[1], $parts[2], array($samples->ecPublicKeyPem))) {
            $failures[] = 'nudge: verified with an EC key';
        }
        if (nudgeSignatureVerifies($parts[0], $parts[1] . ' ', $parts[2], $keys)) {
            $failures[] = 'nudge: verified over another body';
        }
    }
}

echo json_encode(array('installedVersion' => installedModuleVersion(), 'cases' => count($samples->cases), 'nudgesVerified' => $nudgesVerified, 'failures' => $failures));
