<?php
// Dev site only: runs the module's moduleFolderUrlPath over folders made for the check, nested and
// linked ones included, which the dev site's own single folder cannot show.

const MODULE_DIR = '/var/www/html/smartcars';

header('Content-Type: application/json');
$version = isset($_GET['v']) && is_string($_GET['v']) && preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $_GET['v']) === 1 ? $_GET['v'] : null;
if ($version === null) {
    http_response_code(500);
    echo json_encode(array('error' => 'no version given'));
    exit;
}
require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/signed-requests.php';

$base = sys_get_temp_dir() . '/script-url-check-' . bin2hex(random_bytes(8));

function removeFixtures($base)
{
    foreach (array('/site-link', '/site/linked-out') as $link) {
        if (is_link($base . $link)) {
            unlink($base . $link);
        }
    }
    foreach (array('/site/tools/smartcars', '/site/tools', '/site/smartcars', '/site', '/site2/smartcars', '/site2', '/elsewhere/smartcars', '/elsewhere', '') as $folder) {
        if (is_dir($base . $folder)) {
            rmdir($base . $folder);
        }
    }
}

// A missing folder or link would make the cases expecting null pass through the missing-path branch instead.
function failFixture($base, $path)
{
    removeFixtures($base);
    http_response_code(500);
    echo json_encode(array('error' => 'fixture setup failed: ' . $path));
    exit;
}

foreach (array('/site/smartcars', '/site/tools/smartcars', '/site2/smartcars', '/elsewhere/smartcars') as $folder) {
    if (!@mkdir($base . $folder, 0700, true)) {
        failFixture($base, $folder);
    }
}
foreach (array('/site-link' => '/site', '/site/linked-out' => '/elsewhere/smartcars') as $link => $target) {
    if (!@symlink($base . $target, $base . $link)) {
        failFixture($base, $link);
    }
}

$cases = array(
    array('/site/smartcars', '/site', '/smartcars'),
    array('/site/tools/smartcars', '/site/', '/tools/smartcars'),
    array('/site-link/tools/smartcars', '/site', '/tools/smartcars'),
    array('/site/smartcars', '/site-link/', '/smartcars'),
    array('/site2/smartcars', '/site', null),
    array('/site/linked-out', '/site', null),
    array('/site/missing', '/site', null),
);
$failures = array();
foreach ($cases as $case) {
    $actual = moduleFolderUrlPath($base . $case[0], $base . $case[1]);
    if ($actual !== $case[2]) {
        $failures[] = $case[0] . ' under ' . $case[1] . ': expected ' . json_encode($case[2]) . ', got ' . json_encode($actual);
    }
}

removeFixtures($base);

echo json_encode(array('cases' => count($cases), 'failures' => $failures));
