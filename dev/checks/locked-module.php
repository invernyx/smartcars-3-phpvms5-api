<?php
// Dev site only: keeps a second copy of the module at /smartcars-locked/, on the container's own file system,
// where a folder's mode binds the web server (on the site's bind mount Docker Desktop ignores it), so the
// checks can show a module with a folder it cannot write (dev/checks/auto_update.sh).
//
//   ?do=make         copies the site's module folder there, replacing what was there
//   ?do=lock&v=X     makes X/handlers/phpvms5/data read-only (&mode=unlistable: writable but not listable);
//                    ?do=unlock&v=X undoes it
//   ?do=fingerprint  a hash of every name, mode and file there

const SOURCE = '/var/www/html/smartcars';
const TARGET = '/var/www/html/smartcars-locked';
const LOCKED_FOLDER = '/handlers/phpvms5/data';

function entriesUnder($folder)
{
    $entries = array();
    foreach (scandir($folder) as $name) {
        if ($name === '.' || $name === '..') {
            continue;
        }
        $entries[] = $folder . '/' . $name;
        if (is_dir($folder . '/' . $name) && !is_link($folder . '/' . $name)) {
            $entries = array_merge($entries, entriesUnder($folder . '/' . $name));
        }
    }
    return $entries;
}

header('Content-Type: application/json');
$action = isset($_GET['do']) && is_string($_GET['do']) ? $_GET['do'] : '';
$version = isset($_GET['v']) && is_string($_GET['v']) && preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $_GET['v']) === 1 ? $_GET['v'] : null;

if ($action === 'make') {
    $old = entriesUnder(TARGET);
    foreach ($old as $path) {
        if (is_dir($path)) {
            chmod($path, 0755);
        }
    }
    foreach (array_reverse($old) as $path) {
        is_dir($path) && !is_link($path) ? rmdir($path) : unlink($path);
    }
    foreach (entriesUnder(SOURCE) as $path) {
        $copy = TARGET . substr($path, strlen(SOURCE));
        is_dir($path) ? mkdir($copy, 0755) : copy($path, $copy);
    }
    echo json_encode(array('entries' => count(entriesUnder(TARGET))));
    exit;
}
if (($action === 'lock' || $action === 'unlock') && $version !== null && is_dir(TARGET . '/' . $version . LOCKED_FOLDER)) {
    $lockedMode = isset($_GET['mode']) && $_GET['mode'] === 'unlistable' ? 0333 : 0555;
    echo json_encode(array('isDone' => chmod(TARGET . '/' . $version . LOCKED_FOLDER, $action === 'lock' ? $lockedMode : 0755)));
    exit;
}
if ($action === 'fingerprint') {
    $lines = array();
    foreach (entriesUnder(TARGET) as $path) {
        $lines[] = $path . ' ' . decoct(fileperms($path)) . ' ' . (is_file($path) ? md5_file($path) : '-');
    }
    echo json_encode(array('fingerprint' => md5(implode("\n", $lines)), 'entries' => count($lines)));
    exit;
}
http_response_code(400);
echo json_encode(array('error' => 'unknown action, or no such version'));
