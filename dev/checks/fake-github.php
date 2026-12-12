<?php
// Dev site only: stands in for GitHub in the auto-update checks (dev/checks/auto_update.sh). The dev site's
// local.config.php points the module's release source here (SMARTCARS_DEV_RELEASE_SOURCE), which the module
// honours only where SMARTCARS_DEV_SITE is true.
//
//   POST /admin                    sets what the fake answers: {"latest": [<release> | null, ...], "delaySec": n}
//                                  a release is {"tag": "v2.1.1", "variant": "<asset variant>", "release": "<release variant>"};
//                                  the list is answered in order, its last entry again from then on; null is no release (404)
//   GET  /admin                    the state, with the number of requests each route got
//   GET  /repos/.../releases/latest
//   GET  /asset/<variant>/<version>/<name>
//   GET  /health/<same|foreign>/   a redirect to the module's script URL, on this host or on another name for it

const STATE_FOLDER = '/tmp/smartcars-fake-github';
const STATE_FILE = STATE_FOLDER . '/state.json';
const RELEASES_FOLDER = '/var/www/releases';
const MODULE_PATH = '/smartcars/api/phpvms5/';
const OTHER_HOST = 'localhost';
const BIG_BYTES = 11534336;
const TOP_LEVEL_FILES = array('api.php', '.htaccess', 'LICENSE', 'README.md', 'smartcars-config.sample.php');

function answerJson($status, $value)
{
    http_response_code($status);
    header('Content-Type: application/json');
    echo json_encode($value);
    exit;
}

function readState()
{
    $state = is_file(STATE_FILE) ? json_decode((string) file_get_contents(STATE_FILE), true) : null;
    if (!is_array($state)) {
        $state = array();
    }
    return array_replace(array('latest' => array(), 'delaySec' => 0, 'hits' => array('latest' => 0, 'asset' => 0, 'health' => 0)), $state);
}

function writeState(array $state)
{
    if (!is_dir(STATE_FOLDER)) {
        mkdir(STATE_FOLDER, 0700, true);
    }
    file_put_contents(STATE_FILE, json_encode($state), LOCK_EX);
}

function countHit($route)
{
    $state = readState();
    $state['hits'][$route]++;
    writeState($state);
    return $state;
}

function baseUrl()
{
    return 'http://' . $_SERVER['HTTP_HOST'] . $_SERVER['SCRIPT_NAME'];
}

function redirectTo($url)
{
    http_response_code(302);
    header('Location: ' . $url);
    exit;
}

function versionOfTag($tag)
{
    return ltrim($tag, 'v');
}

function assetName($version)
{
    return 'smartcars-phpvms5-api-' . $version . '.zip';
}

function answerLatest()
{
    $state = countHit('latest');
    if ($state['delaySec'] > 0) {
        sleep($state['delaySec']);
    }
    $list = $state['latest'];
    $release = $list === array() ? null : $list[min($state['hits']['latest'], count($list)) - 1];
    if ($release === null) {
        answerJson(404, array('message' => 'Not Found'));
    }
    $kind = isset($release['release']) ? $release['release'] : 'plain';
    $variant = isset($release['variant']) ? $release['variant'] : 'good';
    $version = versionOfTag($release['tag']);
    $assetUrl = baseUrl() . '/asset/' . $variant . '/' . $version . '/' . assetName($version);
    if ($kind === 'foreign-asset') {
        $assetUrl = str_replace('://' . $_SERVER['HTTP_HOST'] . '/', '://' . OTHER_HOST . '/', $assetUrl);
    }
    if ($kind === 'other-repository-asset') {
        $assetUrl = 'https://github.com/invernyx/other-repository/releases/download/' . $release['tag'] . '/' . assetName($version);
    }
    $assets = array(array('name' => 'notes.txt', 'browser_download_url' => baseUrl() . '/asset/not-zip/' . $version . '/notes.txt'));
    if ($kind !== 'no-asset') {
        $assets[] = array('name' => assetName($version), 'browser_download_url' => $assetUrl);
    }
    answerJson(200, array(
        'tag_name' => $release['tag'],
        'draft' => $kind === 'draft',
        'prerelease' => $kind === 'prerelease',
        'assets' => $assets,
    ));
}

function goodArchivePath($version)
{
    $path = RELEASES_FOLDER . '/' . assetName($version);
    if (preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $version) !== 1 || !is_file($path)) {
        answerJson(404, array('message' => 'no such test release; dev/check.sh builds them (dev/build-test-releases.sh)'));
    }
    return $path;
}

function sendFile($path)
{
    header('Content-Type: application/octet-stream');
    header('Content-Length: ' . filesize($path));
    readfile($path);
    exit;
}

/**
 * The good archive of a version with one thing wrong, named by the variant.
 */
function hostileArchive($variant, $version)
{
    $good = new ZipArchive();
    if ($good->open(goodArchivePath($version)) !== true) {
        answerJson(500, array('message' => 'the test release could not be opened'));
    }
    if (!is_dir(STATE_FOLDER)) {
        mkdir(STATE_FOLDER, 0700, true);
    }
    $path = STATE_FOLDER . '/' . $variant . '-' . $version . '.zip';
    @unlink($path);
    $zip = new ZipArchive();
    $zip->open($path, ZipArchive::CREATE);
    $handler = $version . '/handlers/phpvms5/';
    for ($index = 0; $index < $good->numFiles; $index++) {
        $name = $good->getNameIndex($index);
        $data = $good->getFromIndex($index);
        if ($variant === 'wrong-version') {
            $name = preg_replace('/\A' . preg_quote($version, '/') . '\//', '9.9.9/', $name);
        }
        if ($variant === 'missing-top' && $name === '.htaccess') {
            continue;
        }
        if ($variant === 'no-environment' && $name === $handler . 'environment.php') {
            continue;
        }
        if ($name === 'api.php') {
            if ($variant === 'health') {
                $data = str_replace("'apiVersion' => \$apiVersion", "'apiVersion' => '0.0.1'", $data);
            } else if ($variant === 'stale' || $variant === 'stale-forever') {
                // Answers the version before it, as a web server still running the old api.php from its cache would: for 4 s, or for good.
                $parts = explode('.', $version);
                $previous = $parts[0] . '.' . $parts[1] . '.' . ($parts[2] - 1);
                $isStale = $variant === 'stale' ? 'time() < filemtime(__FILE__) + 4' : 'true';
                $data = str_replace("'apiVersion' => \$apiVersion", "'apiVersion' => (" . $isStale . " ? '" . $previous . "' : \$apiVersion)", $data);
            } else if ($variant === 'fatal') {
                $data = "<?php\n\$defaultVersion = '" . $version . "';\nfakeGithubMissingFunction();\n";
            } else if ($variant === 'wrong-default-version') {
                $data = str_replace("\$defaultVersion = '" . $version . "';", "\$defaultVersion = '9.9.9';", $data);
            } else if ($variant === 'no-default-version') {
                $data = str_replace("\$defaultVersion = '" . $version . "';", "\$defaultVersion = \"" . $version . "\";", $data);
            }
        }
        if (substr($name, -1) === '/') {
            $zip->addEmptyDir(rtrim($name, '/'));
        } else {
            $zip->addFromString($name, $data);
        }
    }
    $good->close();
    $evil = "<?php\necho 'evil';\n";
    switch ($variant) {
        case 'dotdot':
            $zip->addFromString('../../../evil-dotdot.php', $evil);
            $zip->addFromString($handler . '../../../../core/modules/evil-dotdot.php', $evil);
            break;
        case 'absolute':
            $zip->addFromString('/var/www/html/smartcars/evil-absolute.php', $evil);
            break;
        case 'backslash':
            $zip->addFromString('..\\..\\..\\evil-backslash.php', $evil);
            break;
        case 'symlink':
            $zip->addFromString($handler . 'link.php', '/var/www/html/smartcars/smartcars-config.php');
            $zip->setExternalAttributesName($handler . 'link.php', ZipArchive::OPSYS_UNIX, 0120777 << 16);
            break;
        case 'second-version':
            $zip->addFromString('9.9.9/handlers/phpvms5/environment.php', $evil);
            break;
        case 'pem':
            $zip->addFromString($handler . 'assets/smartcars-nudge-test-key.PEM', 'not a key');
            break;
        case 'top-pem':
            $zip->addFromString('smartcars-nudge-test-key.pem', 'not a key');
            break;
        case 'config':
            $zip->addFromString('smartcars-config.php', "<?php\nreturn array('autoUpdate' => false);\n");
            break;
        case 'nested-config':
            $zip->addFromString($version . '/smartcars-config.php', "<?php\nreturn array();\n");
            break;
        case 'syntax':
            $zip->addFromString($handler . 'assets/broken.php', "<?php\nfunction broken( {\n");
            break;
        case 'extra-top':
            $zip->addFromString('evil-extra.php', $evil);
            break;
    }
    $zip->close();
    return $path;
}

function answerAsset($variant, $version, $name)
{
    countHit('asset');
    $self = baseUrl() . '/asset/';
    $rest = '/' . $version . '/' . $name;
    if ($variant === 'good') {
        sendFile(goodArchivePath($version));
    }
    if ($variant === 'redirect') {
        redirectTo($self . 'good' . $rest);
    }
    if ($variant === 'redirect-relative') {
        redirectTo($_SERVER['SCRIPT_NAME'] . '/asset/good' . $rest);
    }
    if ($variant === 'redirect-foreign') {
        redirectTo(str_replace('://' . $_SERVER['HTTP_HOST'] . '/', '://' . OTHER_HOST . '/', $self) . 'good' . $rest);
    }
    if (preg_match('/\Ahops-([0-9]+)\z/', $variant, $match) === 1) {
        $left = intval($match[1]);
        redirectTo($self . ($left <= 1 ? 'good' : 'hops-' . ($left - 1)) . $rest);
    }
    if ($variant === 'big' || $variant === 'big-length') {
        header('Content-Type: application/octet-stream');
        if ($variant === 'big-length') {
            header('Content-Length: ' . BIG_BYTES);
        }
        $chunk = str_repeat('0', 65536);
        for ($sent = 0; $sent < BIG_BYTES; $sent += strlen($chunk)) {
            echo $chunk;
        }
        exit;
    }
    if ($variant === 'not-zip') {
        header('Content-Type: application/octet-stream');
        echo 'this is not an archive';
        exit;
    }
    if ($variant === 'status-500') {
        answerJson(500, array('message' => 'Server Error'));
    }
    sendFile(hostileArchive($variant, $version));
}

$path = (string) substr(explode('?', $_SERVER['REQUEST_URI'])[0], strlen($_SERVER['SCRIPT_NAME']));

if ($path === '/admin') {
    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        $wanted = json_decode((string) file_get_contents('php://input'), true);
        if (!is_array($wanted)) {
            answerJson(400, array('message' => 'the body is not a JSON object'));
        }
        @unlink(STATE_FILE);
        $state = readState();
        $state['latest'] = isset($wanted['latest']) && is_array($wanted['latest']) ? array_values($wanted['latest']) : array();
        $state['delaySec'] = isset($wanted['delaySec']) ? intval($wanted['delaySec']) : 0;
        writeState($state);
    }
    answerJson(200, readState());
}
if (preg_match('/\A\/repos\/[^\/]+\/[^\/]+\/releases\/latest\z/', $path) === 1) {
    answerLatest();
}
if (preg_match('/\A\/asset\/([a-z0-9-]+)\/([0-9.]+)\/([A-Za-z0-9._-]+)\z/', $path, $match) === 1) {
    answerAsset($match[1], $match[2], $match[3]);
}
if (preg_match('/\A\/health\/(same|foreign)\/\z/', $path, $match) === 1) {
    countHit('health');
    redirectTo('http://' . ($match[1] === 'same' ? $_SERVER['HTTP_HOST'] : OTHER_HOST) . MODULE_PATH);
}
answerJson(404, array('message' => 'Not Found'));
