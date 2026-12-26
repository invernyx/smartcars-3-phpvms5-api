<?php
// Dev site only: puts a sample config in place with the module's own functions, in a folder made for the
// check, over a site config that exists and where there is none, and answers what each left.

const MODULE_DIR = '/var/www/html/smartcars';

header('Content-Type: application/json');
$version = isset($_GET['v']) && is_string($_GET['v']) && preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $_GET['v']) === 1 ? $_GET['v'] : null;
if ($version === null) {
    http_response_code(500);
    echo json_encode(array('error' => 'no version given'));
    exit;
}
require_once MODULE_DIR . '/' . $version . '/handlers/phpvms5/assets/config.php';

$base = sys_get_temp_dir() . '/config-place-check-' . bin2hex(random_bytes(8));
mkdir($base);
$samplePath = $base . '/smartcars-config.sample.php';
$sitePath = $base . '/smartcars-config.php';
$temporaryPath = $base . '/temporary.tmp';
file_put_contents($samplePath, "<?php\nreturn array('sample' => true);\n");

function folderFiles($base)
{
    $names = array_values(array_diff(scandir($base), array('.', '..')));
    sort($names);
    return implode(',', $names);
}

$answer = array();

file_put_contents($sitePath, 'site');
copy($samplePath, $temporaryPath);
$answer['overExisting'] = array(
    'isPlaced' => placeWithoutReplacing($temporaryPath, $sitePath),
    'site' => file_get_contents($sitePath),
);
unlink($temporaryPath);
unlink($sitePath);

copy($samplePath, $temporaryPath);
$answer['overNothing'] = array(
    'isPlaced' => placeWithoutReplacing($temporaryPath, $sitePath),
    'isSample' => file_get_contents($sitePath) === file_get_contents($samplePath),
    'isTemporaryKept' => file_exists($temporaryPath),
);
@unlink($temporaryPath);
unlink($sitePath);

file_put_contents($sitePath, 'site');
placeSampleConfig($samplePath, $sitePath);
$answer['sampleOverExisting'] = array('site' => file_get_contents($sitePath), 'files' => folderFiles($base));
unlink($sitePath);

placeSampleConfig($samplePath, $sitePath);
$answer['sampleOverNothing'] = array('isSample' => file_get_contents($sitePath) === file_get_contents($samplePath), 'files' => folderFiles($base));

foreach (array_diff(scandir($base), array('.', '..')) as $name) {
    unlink($base . '/' . $name);
}
rmdir($base);
echo json_encode($answer);
