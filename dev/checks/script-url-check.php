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
foreach (array('/site/smartcars', '/site/tools/smartcars', '/site2/smartcars', '/elsewhere/smartcars') as $folder) {
    mkdir($base . $folder, 0700, true);
}
symlink($base . '/site', $base . '/site-link');
symlink($base . '/elsewhere/smartcars', $base . '/site/linked-out');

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

unlink($base . '/site-link');
unlink($base . '/site/linked-out');
foreach (array('/site/tools/smartcars', '/site/tools', '/site/smartcars', '/site', '/site2/smartcars', '/site2', '/elsewhere/smartcars', '/elsewhere', '') as $folder) {
    rmdir($base . $folder);
}

echo json_encode(array('cases' => count($cases), 'failures' => $failures));
