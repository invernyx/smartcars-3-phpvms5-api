<?php
// Dev site only: asks the module's updater where it reads releases from and which addresses it would
// download from and which redirects its health check follows, as the dev site (dev=1) or as a live site that still holds the dev constant (dev=0), and
// runs its HTTP client, with curl and with PHP streams, against the fake GitHub's redirects and oversized
// answers (dev/checks/fake-github.php).
// With rollback=1 it instead runs the updater's rollback on a scratch module folder in /tmp, whose backup
// cannot be put back unless restorable=1, and answers what is left; the result goes to the site's database.
// With retire=1 it removes a scratch replaced version folder in /tmp the way a finished update does, with a
// backup folder the web server cannot write when locked=1, and answers what is left.

const MODULE_DIR = '/var/www/html/smartcars';
const MAX_BYTES = 10485760;
const TIMEOUT_SEC = 20;
const MAX_REDIRECTS = 5;

header('Content-Type: application/json');
$version = isset($_GET['v']) && is_string($_GET['v']) && preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $_GET['v']) === 1 ? $_GET['v'] : null;
$release = isset($_GET['release']) && is_string($_GET['release']) && preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $_GET['release']) === 1 ? $_GET['release'] : null;
if ($version === null || $release === null) {
    http_response_code(500);
    echo json_encode(array('error' => 'no version or no release given'));
    exit;
}
$fake = 'http://' . $_SERVER['HTTP_HOST'] . dirname($_SERVER['SCRIPT_NAME']) . '/fake-github.php';
define('SMARTCARS_DEV_RELEASE_SOURCE', $fake . '/repos/invernyx/smartcars-3-phpvms5-api/releases/latest');
define('SMARTCARS_DEV_SITE', isset($_GET['dev']) && $_GET['dev'] === '1');
require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/auto-update.php';

if (isset($_GET['rollback']) && $_GET['rollback'] === '1') {
    require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/database.php';
    define('dbName', 'phpvms');
    define('dbHost', 'db');
    define('dbUsername', 'phpvms');
    define('dbPassword', 'phpvms');
    $root = '/tmp/smartcars-rollback-check';
    $staging = $root . '/9.9.8/.update-0123456789abcdef';
    $backup = $staging . '/backup';
    if (is_dir($backup)) {
        chmod($backup, 0755);
    }
    autoUpdateDeleteTree($root);
    mkdir($backup, 0755, true);
    mkdir($root . '/9.9.9');
    file_put_contents($root . '/9.9.9/environment.php', "<?php\n");
    file_put_contents($root . '/api.php', "<?php\n\$defaultVersion = '9.9.9';\n");
    file_put_contents($backup . '/api.php', "<?php\n\$defaultVersion = '9.9.8';\n");
    file_put_contents($backup . '/complete', '');
    // The web server does not run as root: a backup folder it cannot write keeps api.php from being renamed out of it.
    if (!isset($_GET['restorable']) || $_GET['restorable'] !== '1') {
        chmod($backup, 0555);
    }
    $database = new Database(dbName, dbHost, dbUsername, dbPassword);
    autoUpdateRollBack($database, $root, '9.9.9', '9.9.8', $staging, 'the health check answered 500');
    clearstatcache();
    echo json_encode(array(
        'served' => apiFileVersion($root . '/api.php'),
        'isNewFolderKept' => is_dir($root . '/9.9.9'),
        'isBackupKept' => is_file($backup . '/api.php'),
    ));
    if (is_dir($backup)) {
        chmod($backup, 0755);
    }
    autoUpdateDeleteTree($root);
    exit;
}

if (isset($_GET['retire']) && $_GET['retire'] === '1') {
    require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/database.php';
    define('dbName', 'phpvms');
    define('dbHost', 'db');
    define('dbUsername', 'phpvms');
    define('dbPassword', 'phpvms');
    $root = '/tmp/smartcars-retire-check';
    $staging = $root . '/9.9.8/.update-0123456789abcdef';
    $backup = $staging . '/backup';
    if (is_dir($backup)) {
        chmod($backup, 0755);
    }
    autoUpdateDeleteTree($root);
    mkdir($backup, 0755, true);
    mkdir($root . '/9.9.8/handlers/phpvms5', 0755, true);
    file_put_contents($root . '/9.9.8/handlers/phpvms5/environment.php', "<?php\n");
    foreach (array('.htaccess', 'LICENSE', 'README.md') as $file) {
        file_put_contents($backup . '/' . $file, 'old ' . $file);
    }
    file_put_contents($backup . '/api.php', "<?php\n\$defaultVersion = '9.9.8';\n");
    file_put_contents($backup . '/complete', '');
    // A backup folder the web server cannot write keeps its marker from being removed.
    if (isset($_GET['locked']) && $_GET['locked'] === '1') {
        chmod($backup, 0555);
    }
    $database = new Database(dbName, dbHost, dbUsername, dbPassword);
    try {
        $refusal = null;
        $isRemoved = autoUpdateRemoveReplacedFolder($database, $root, '9.9.8', $staging);
    } catch (AutoUpdateFailure $e) {
        $refusal = $e->getMessage();
        $isRemoved = false;
    }
    clearstatcache();
    $left = array();
    foreach (array('.htaccess', 'LICENSE', 'README.md', 'api.php', 'complete') as $file) {
        if (is_file($backup . '/' . $file)) {
            $left[] = $file;
        }
    }
    echo json_encode(array(
        'refusal' => $refusal,
        'isRemoved' => $isRemoved,
        'isFolderKept' => is_dir($root . '/9.9.8'),
        'isHandlerKept' => is_file($root . '/9.9.8/handlers/phpvms5/environment.php'),
        'backupLeft' => implode(',', $left),
    ));
    if (is_dir($backup)) {
        chmod($backup, 0755);
    }
    autoUpdateDeleteTree($root);
    exit;
}

$addresses = array(
    'https://api.github.com/repos/invernyx/smartcars-3-phpvms5-api/releases/latest',
    'https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v1.0.0/a.zip',
    'https://release-assets.githubusercontent.com/a?sig=b%3D&c=d',
    'https://GitHub.com/a',
    'http://github.com/a',
    'https://github.com:8443/a',
    'https://evilgithub.com/a',
    'https://github.com.evil.example/a',
    'https://evil.example/github.com',
    'https://evil.example/?github.com',
    'https://github.com@evil.example/a',
    'https://evil.example#@github.com/a',
    'https://github.com#@evil.example/',
    'https://github.com?@evil.example/',
    'https://github.com?a',
    'https://github.com\\@evil.example/a',
    'https://evil.example\\.github.com/a',
    'https://githubusercontent.com.evil.example/a',
    'ftp://github.com/a',
    'file:///etc/passwd',
    '//github.com/a',
    $fake . '/asset/good/' . $release . '/a.zip',
    'http://localhost/smartcars-dev/fake-github.php/asset/good/' . $release . '/a.zip',
);
$allowed = array();
foreach ($addresses as $address) {
    $allowed[$address] = isAutoUpdateSourceUrl($address);
}

$assetAddresses = array(
    'https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v' . $release . '/smartcars-phpvms5-api-' . $release . '.zip',
    'https://github.com/invernyx/other-repository/releases/download/v' . $release . '/smartcars-phpvms5-api-' . $release . '.zip',
    'https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/../../../other-repository/a.zip',
    'https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v' . $release . '/..',
    'https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v' . $release . '/a/b.zip',
    'https://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v' . $release . '/a.zip?x=y',
    'http://github.com/invernyx/smartcars-3-phpvms5-api/releases/download/v' . $release . '/a.zip',
    'https://release-assets.githubusercontent.com/a.zip',
    $fake . '/asset/good/' . $release . '/a.zip',
);
$assetAllowed = array();
foreach ($assetAddresses as $address) {
    $assetAllowed[$address] = isAutoUpdateAssetUrl($address);
}

$healthOrigins = array('https://web/smartcars/api/phpvms5/', 'http://web/smartcars/api/phpvms5/');
$healthTargets = array('https://web/elsewhere/', 'https://web:443/elsewhere/', 'https://web:8443/elsewhere/', 'http://web/elsewhere/', 'http://web:8080/elsewhere/', 'https://localhost/elsewhere/');
$healthAllowed = array();
foreach ($healthOrigins as $origin) {
    foreach ($healthTargets as $target) {
        $healthAllowed[$origin . ' ' . $target] = isAutoUpdateHealthRedirectAllowed($origin, $origin, $target);
    }
}
$healthHops = array(
    array('http://web/smartcars/api/phpvms5/', 'https://web/x/', 'http://web/elsewhere/'),
    array('http://web/smartcars/api/phpvms5/', 'http://web/x/', 'http://web/elsewhere/'),
    array('http://web/smartcars/api/phpvms5/', 'https://web/x/', 'https://web/elsewhere/'),
    array('https://web/smartcars/api/phpvms5/', 'https://web/x/', 'https://web:443/elsewhere/'),
);
$healthHopAllowed = array();
foreach ($healthHops as $hop) {
    $healthHopAllowed[implode(' ', $hop)] = isAutoUpdateHealthRedirectAllowed($hop[0], $hop[1], $hop[2]);
}

$healthSequences = array(
    array('http://web/smartcars/api/phpvms5/', 'https://web/x/', 'http://web/elsewhere/'),
    array('http://web/smartcars/api/phpvms5/', 'https://web:443/x/'),
    array('http://web/smartcars/api/phpvms5/', 'http://web/x/', 'http://web/y/'),
);
$healthSequenceAllowed = array();
foreach ($healthSequences as $sequence) {
    $isAllowed = autoUpdateHealthRedirectRule($sequence[0]);
    $answers = array();
    foreach ($sequence as $hop => $url) {
        $answers[] = $isAllowed($url, $hop) ? 'allowed' : 'refused';
    }
    $healthSequenceAllowed[implode(' ', $sequence)] = implode(',', $answers);
}

$fetches = array();
$asset = '/' . $release . '/smartcars-phpvms5-api-' . $release . '.zip';
foreach (array('curl', 'streams') as $client) {
    foreach (array('good', 'redirect', 'redirect-relative', 'hops-5', 'hops-6', 'redirect-foreign', 'big', 'big-length') as $variant) {
        try {
            $answer = autoUpdateHttpGet($fake . '/asset/' . $variant . $asset, 'application/octet-stream', TIMEOUT_SEC, MAX_BYTES, null, 'isAutoUpdateSourceUrl', MAX_REDIRECTS, $client);
            $fetches[$client . ' ' . $variant] = 'answered ' . $answer['status'] . ' with ' . strlen($answer['body']) . ' bytes';
        } catch (AutoUpdateFailure $e) {
            $fetches[$client . ' ' . $variant] = 'refused: ' . $e->getMessage();
        }
    }
}

$clients = array(
    'curl and allow_url_fopen' => autoUpdateHttpClient(true, true),
    'curl only' => autoUpdateHttpClient(true, false),
    'allow_url_fopen only' => autoUpdateHttpClient(false, true),
    'neither' => autoUpdateHttpClient(false, false),
    'this PHP' => autoUpdateHttpClient(),
);

echo json_encode(array('releaseUrl' => autoUpdateReleaseUrl(), 'allowed' => $allowed, 'assetAllowed' => $assetAllowed, 'healthAllowed' => $healthAllowed, 'healthHopAllowed' => $healthHopAllowed, 'healthSequenceAllowed' => $healthSequenceAllowed, 'fetches' => $fetches, 'clients' => $clients));
