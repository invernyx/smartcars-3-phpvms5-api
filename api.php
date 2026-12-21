<?php
// smartCARS 2.2.0 API
// Requires PHP 7.0 or later

header('Content-type: application/json');
if (!function_exists("http_response_code")) {
    function http_response_code($code)
    {
        header('X-PHP-Response-Code: ' . $code, true, $code);
    }
}

// Modify both of these to `1` to enable debugging
ini_set('display_errors', 0);
ini_set('display_startup_errors', 0);

header('Access-Control-Allow-Methods: GET, POST, OPTIONS, HEAD');
header("Access-Control-Allow-Headers: Content-Type, Access-Control-Allow-Headers, Authorization, X-Requested-With");
header('Access-Control-Allow-Origin: *');

$urlNoQuery = explode('?', $_SERVER['REQUEST_URI']);
$requestURL = explode('/', $urlNoQuery[0]);
if ($requestURL[0] === '')
    array_splice($requestURL, 0, 1);

$foundAPI = false;
for ($i = 0; $i < count($requestURL);) {
    $req = trim(strtolower($requestURL[$i]));
    if ($foundAPI === false || $req == '' || $req == null)
        array_splice($requestURL, $i, 1);
    else
        $i++;
    if ($req == 'api.php' || $req == 'api')
        $foundAPI = true;
}

class RouteAnswer extends Exception
{
    public $status;
    public $body;

    public function __construct($status, array $body)
    {
        parent::__construct(isset($body['message']) ? $body['message'] : '');
        $this->status = $status;
        $this->body = $body;
    }
}

$answerCatchDepth = 0;

function sendRouteAnswer($status, array $body, $exit = true)
{
    // Inside catchRouteAnswer, a refusal from a shared helper ends one batch entry instead of the whole request.
    if ($GLOBALS['answerCatchDepth'] > 0)
        throw new RouteAnswer($status, $body);
    http_response_code($status);
    echo (json_encode($body));
    if ($exit)
        exit;
}

function catchRouteAnswer(callable $work)
{
    $GLOBALS['answerCatchDepth']++;
    try {
        return $work();
    } catch (RouteAnswer $answer) {
        return array('status' => $answer->status, 'body' => $answer->body);
    } finally {
        $GLOBALS['answerCatchDepth']--;
    }
}

function error($httpCode, $message, $exit = true)
{
    sendRouteAnswer($httpCode, array('message' => $message), $exit);
}

function refuse($status, $message, $code)
{
    sendRouteAnswer($status, array('message' => $message, 'code' => $code));
}

function assertData($source, $data)
{
    $invalidData = array();
    foreach ($data as $name => $type) {
        $valid = false;
        if (isset($source[$name])) {
            switch (strtolower($type)) {
                case 'integer':
                case 'int':
                    if (is_int($source[$name]))
                        $valid = true;
                    if (is_numeric($source[$name]))
                        $valid = true;
                    break;
                case 'float':
                case 'double':
                    if (is_float($source[$name]))
                        $valid = true;
                    if (is_numeric($source[$name]))
                        $valid = true;
                    break;
                case 'latitude':
                    if (is_numeric($source[$name]) && $source[$name] >= -90 && $source[$name] <= 90)
                        $valid = true;
                    break;
                case 'longitude':
                    if (is_numeric($source[$name]) && $source[$name] >= -180 && $source[$name] <= 180)
                        $valid = true;
                    break;
                case 'heading':
                    if (is_numeric($source[$name]) && $source[$name] >= 0 && $source[$name] <= 360)
                        $valid = true;
                    break;
                case 'date':
                    if (strtotime($source[$name]) !== false)
                        $valid = true;
                    break;
                case 'string':
                    if (is_string($source[$name]))
                        $valid = true;
                    break;
                case 'email':
                    if (filter_var($source[$name], FILTER_VALIDATE_EMAIL))
                        $valid = true;
                    break;
                case 'flight':
                case 'flightNumber':
                    if (is_string($source[$name]) && preg_match('/[A-Z]{3}[A-Z0-9]{1,}/mi', $source[$name]))
                        $valid = true;
                    break;
                case 'airport':
                    if (is_string($source[$name]) && preg_match('/[A-Z0-9]{3,4}/mi', $source[$name]))
                        $valid = true;
                    break;
                case 'airline':
                    if (is_string($source[$name]) && preg_match('/[A-Z]{3}/mi', $source[$name]))
                        $valid = true;
                    break;
                case 'route':
                case 'routePoint':
                case 'waypoint':
                    if (is_string($source[$name]) && preg_match('/((0?[1-9]|[1-2]\\d|3[0-6])[LCR]?)|([A-Z]{5})|([A-Z]{3})|([A-Z]{1-3})/mi', $source[$name]))
                        $valid = true;
                    break;
                case 'network':
                    if (is_string($source[$name]) && preg_match('/offline|vatsim|pilotedge|ivao|poscon/mi', $source[$name]))
                        $valid = true;
                    break;
                case 'status':
                    if (is_string($source[$name]) && preg_match('/accepted|pending|rejected|denied/mi', $source[$name]))
                        $valid = true;
                    break;
                case 'array':
                    if (is_array($source[$name]))
                        $valid = true;
                    break;
                default:
                    $valid = true;
                    break;
            }
        }
        if (!$valid)
            array_push($invalidData, $name . ' (expected `' . $type . '` [Raw Type: `' . gettype($source[$name] ?? null) . '`])');
    }

    if (count($invalidData) > 0) {
        $message = 'Invalid ';
        if (count($invalidData) > 1)
            $message .= 'types for ';
        else
            $message .= 'type for ';

        $firstItem = true;
        foreach ($invalidData as $data) {
            if ($firstItem) {
                $message .= $data;
                $firstItem = false;
            } else
                $message .= ', ' . $data;
        }
        refuse(400, $message, 'invalid_request');
    }
}

function isVersionFolderServable($version, $handler)
{
    $folder = __DIR__ . '/' . $version . '/handlers/' . $handler;
    return file_exists($folder . '/environment.php') && file_exists($folder . '/assets/module.php') && file_exists($folder . '/assets/capabilities.php');
}

/**
 * The version an auto-update cut off after its api.php was in replaced: its folder still holds the completed
 * backup of the files the update replaced. Null when there is none.
 */
function interruptedUpdatePreviousVersion($defaultVersion, $handler)
{
    // @ here and below: a folder that cannot be listed warns; it then holds no backup to recover from.
    $names = @scandir(__DIR__);
    foreach ($names === false ? array() : $names as $name) {
        if ($name === $defaultVersion || preg_match('/\A[0-9]+\.[0-9]+\.[0-9]+\z/', $name) !== 1 || !isVersionFolderServable($name, $handler))
            continue;
        $stagingNames = @scandir(__DIR__ . '/' . $name);
        foreach ($stagingNames === false ? array() : $stagingNames as $stagingName) {
            $backup = __DIR__ . '/' . $name . '/' . $stagingName . '/backup/';
            if (preg_match('/\A\.update-[0-9a-f]+\z/', $stagingName) === 1 && is_file($backup . 'complete') && is_file($backup . 'api.php')
                && strpos((string) file_get_contents($backup . 'api.php'), "\$defaultVersion = '" . $name . "';") !== false)
                return $name;
        }
    }
    return null;
}

$isPreflight = $_SERVER['REQUEST_METHOD'] === 'OPTIONS' || $_SERVER['REQUEST_METHOD'] === 'HEAD';

if (count($requestURL) > 0) {
    $defaultVersion = '2.2.0';
    $handler = $requestURL[0];
    if (!preg_match('/^[a-z0-9_]+$/', $handler) || !file_exists($defaultVersion . '/handlers/' . $handler . '/environment.php')) {
        if ($isPreflight)
            exit;
        error(404, 'The handler provided could not be found');
    }
    $route = strtolower(implode('/', array_slice($requestURL, 1)));
    $apiVersion = $defaultVersion;
    if (isset($_GET['v']) && is_string($_GET['v']) && preg_match('/^\d+\.\d+\.\d+$/', $_GET['v']) && isVersionFolderServable($_GET['v'], $handler)) {
        $apiVersion = $_GET['v'];
    } else if (($route === '' || $route === 'auto-update') && !isset($_SERVER['HTTP_X_SMARTCARS_HEALTH_CHECK'])) {
        // Until an update cut off after its api.php was in is checked, the version it replaced answers the probe and
        // the nudge, so a release too broken to answer them is still checked and rolled back. The check itself asks for the installed one.
        $previousVersion = interruptedUpdatePreviousVersion($defaultVersion, $handler);
        if ($previousVersion !== null)
            $apiVersion = $previousVersion;
    }
    $handlerFolder = $apiVersion . '/handlers/' . $handler;

    require_once($handlerFolder . '/assets/capabilities.php');
    $capabilities = routeCapabilities($route);
    if ($capabilities !== array())
        header('X-SmartCARS-Capability: ' . implode(', ', $capabilities));
    if ($isPreflight)
        exit;

    $routes = array(
        'pilot/login', 'pilot/resume', 'pilot/verify', 'pilot/statistics',
        'flights/book', 'flights/bookings', 'flights/cancel', 'flights/charter', 'flights/complete',
        'flights/destinations', 'flights/divert', 'flights/free/start', 'flights/rebook', 'flights/search',
        'flights/search/arrivals', 'flights/start', 'flights/unbook', 'flights/update', 'flights/update/batch',
        'pireps/analyses', 'pireps/analyses/search', 'pireps/details', 'pireps/latest', 'pireps/search',
        'data/aircraft', 'data/airports', 'data/news',
        'smartcars/register', 'smartcars/token', 'smartcars/token/exchange', 'smartcars/token/revoke',
        'auto-update',
    );
    if ($route !== '' && !in_array($route, $routes, true)) {
        error(404, 'The handler provided could not be found');
    }

    require_once($handlerFolder . '/environment.php');

    if ($route === '') {
        echo (json_encode(array('apiVersion' => $apiVersion, 'handler' => $handler, 'capabilities' => moduleCapabilities())));
        exit;
    }

    $openRoutes = array('pilot/login', 'pilot/resume', 'pilot/verify');
    // Requests smartCARS signs, by the purpose their signature names; they carry no session.
    $signedRoutes = array('smartcars/register' => 'register', 'smartcars/token' => 'token', 'smartcars/token/exchange' => 'exchange', 'smartcars/token/revoke' => 'revoke');
    // smartCARS's update nudge, signed over its raw body in headers of its own; it carries no session either.
    $isNudgeRoute = $route === 'auto-update';
    // Each entry of a batch carries its own pilot's session; the request carries none.
    $isBatchRoute = $route === 'flights/update/batch';

    require_once($handlerFolder . '/assets/database.php');
    require_once($handlerFolder . '/assets/module.php');
    try {
        // I really don't like how these are constants and not variables
        $database = new Database(dbName, dbHost, dbUsername, dbPassword);
    } catch (Exception $e) {
        error(500, 'Database credentials could not be loaded');
    }
    $isSchemaCurrent = ensureModuleSchema($database);
    if ($isSchemaCurrent === null) {
        header('Retry-After: 30');
        error(503, 'The smartCARS tables are being updated, try again in a moment');
    }
    if (!$isSchemaCurrent) {
        error(500, 'The smartCARS tables could not be created or updated');
    }

    if (isset($signedRoutes[$route]) || $isNudgeRoute) {
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
            header('Allow: POST, OPTIONS, HEAD');
            refuse(405, 'Method not allowed', 'invalid_request');
        }
        // The signature covers the raw body: a signed route reads it from $signedBody, never from fields PHP parsed.
        $_POST = array();
        $signedRawBody = null;
        if ($isNudgeRoute) {
            $signedRawBody = (string) file_get_contents('php://input');
        } else {
            require_once($handlerFolder . '/assets/signed-requests.php');
            $signedBody = verifiedSignedBody($database, $signedRoutes[$route], $signedRawBody);
        }
    } else if ($isBatchRoute) {
        if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
            header('Allow: POST, OPTIONS, HEAD');
            refuse(405, 'Method not allowed', 'invalid_request');
        }
        $input = file_get_contents('php://input');
        // Decoded as arrays, {"updates": {"0": ...}} would pass for a list.
        $raw = json_decode($input);
        $_POST = is_object($raw) && isset($raw->updates) && is_array($raw->updates) ? json_decode($input, true) : array();
    } else if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        $json = json_decode(file_get_contents('php://input'), true);
        if ($json !== null)
            $_POST = $json;
    }

    if (!isset($signedRoutes[$route]) && !$isNudgeRoute && !$isBatchRoute && !in_array($route, $openRoutes, true)) {
        $sessionID = '';
        if (isset($_SERVER['HTTP_AUTHORIZATION']) && stripos($_SERVER['HTTP_AUTHORIZATION'], 'Bearer ') === 0) {
            $sessionID = trim(substr($_SERVER['HTTP_AUTHORIZATION'], 7));
        }
        $session = pilotForSession($database, $sessionID);
        if (!isset($session['pilotID'])) {
            if ($session['code'] === null)
                error($session['status'], $session['message']);
            refuse($session['status'], $session['message'], $session['code']);
        }
        $pilot = $session['pilot'];
        $pilotID = $session['pilotID'];
    }

    $routeFile = $handlerFolder . '/' . $route . '.php';
    if (!file_exists($routeFile)) {
        error(404, 'The handler provided could not be found');
    }
    require_once($routeFile);
}
