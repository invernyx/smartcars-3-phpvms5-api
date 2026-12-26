<?php
// Dev site only: runs the samples Convex wrote (infra/convex's airline-request:samples) through the module's
// canonicalScriptUrl and verifier, and answers what differs from what each sample expects.

const SAMPLES_FILE = '/var/www/airline-samples/samples.json';
const MODULE_DIR = '/var/www/html/smartcars';

function moduleVersion()
{
    $version = isset($_GET['v']) && is_string($_GET['v']) ? $_GET['v'] : '';
    return preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $version) === 1 ? $version : null;
}

header('Content-Type: application/json');
$version = moduleVersion();
$samples = json_decode((string) @file_get_contents(SAMPLES_FILE), true);
if ($version === null || !is_array($samples)) {
    http_response_code(500);
    echo json_encode(array('error' => 'no version given or no samples at ' . SAMPLES_FILE));
    exit;
}
require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/signed-requests.php';

$failures = array();
foreach ($samples['canonicalUrls'] as $url) {
    $actual = canonicalScriptUrl($url['input']);
    if ($actual !== $url['expected']) {
        $failures[] = 'canonical URL ' . json_encode($url['input']) . ': expected ' . json_encode($url['expected']) . ', got ' . json_encode($actual);
    }
}

$acceptedCount = 0;
foreach ($samples['cases'] as $case) {
    $keys = $samples['publicKeys'];
    if ($case['listKeys'] !== 'sample') {
        $keys = array_fill_keys(array_keys($keys), $samples['otherKeys'][$case['listKeys']]);
    }
    $siteUrl = canonicalScriptUrl($case['siteScriptUrl']);
    if ($siteUrl === null) {
        $failures[] = $case['name'] . ': the site URL has no form';
        continue;
    }
    $stored = array();
    $recordNonce = function ($nonce, $keepUntil) use (&$stored) {
        if (isset($stored[$nonce])) {
            return false;
        }
        $stored[$nonce] = $keepUntil;
        return true;
    };
    $reason = signedRequestRefusal($case['headers'], $case['body'], $case['purpose'], $siteUrl, $case['now'], $recordNonce, $keys);
    if ($reason !== $case['expected']['reason']) {
        $failures[] = $case['name'] . ': expected ' . json_encode($case['expected']['reason']) . ', got ' . json_encode($reason);
        continue;
    }
    if (($reason === null) !== $case['expected']['isAccepted'] || (count($stored) === 1) !== $case['expected']['isAccepted']) {
        $failures[] = $case['name'] . ': a nonce is stored exactly when the request is accepted';
        continue;
    }
    if ($reason !== null) {
        continue;
    }
    $acceptedCount++;
    if ($stored !== array($case['headers']['nonce'] => intval($case['headers']['expires']) + 60)) {
        $failures[] = $case['name'] . ': the nonce is not kept until its expiry plus 60 s';
    }
    if (signedRequestRefusal($case['headers'], $case['body'], $case['purpose'], $siteUrl, $case['now'], $recordNonce, $keys) !== 'nonce') {
        $failures[] = $case['name'] . ': the same request is accepted twice';
    }
    $refusing = function () {
        return false;
    };
    if (signedRequestRefusal($case['headers'], $case['body'], $case['purpose'], $siteUrl, $case['now'], $refusing, $keys) !== 'nonce') {
        $failures[] = $case['name'] . ': accepted without its nonce stored';
    }
    $late = function () {
        return 'late';
    };
    if (signedRequestRefusal($case['headers'], $case['body'], $case['purpose'], $siteUrl, $case['now'], $late, $keys) !== 'late') {
        $failures[] = $case['name'] . ': a nonce stored too late is not refused as late';
    }
}

echo json_encode(array(
    'canonicalUrls' => count($samples['canonicalUrls']),
    'cases' => count($samples['cases']),
    'accepted' => $acceptedCount,
    'failures' => $failures,
));
