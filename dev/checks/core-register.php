<?php
// Dev site only: registers a pilot through phpVMS 5's own RegistrationData::addUser, and reads a pilot back
// through PilotData::getPilotData, so registration.sh can compare the module's pilots with phpVMS's own.

chdir('/var/www/html');
require '/var/www/html/core/codon.config.php';

header('Content-Type: application/json');

function failWith($message)
{
    http_response_code(500);
    echo json_encode(array('error' => $message));
    exit;
}

if (!defined('SMARTCARS_DEV_SITE') || SMARTCARS_DEV_SITE !== true) {
    failWith('dev site only');
}

if (isset($_GET['read'])) {
    $pilot = PilotData::getPilotData(intval($_GET['read']));
    if (!is_object($pilot)) {
        failWith('no such pilot');
    }
    echo json_encode(array(
        'firstname' => bin2hex($pilot->firstname),
        'lastname' => bin2hex($pilot->lastname),
        'email' => bin2hex($pilot->email),
    ));
    exit;
}

$input = json_decode(file_get_contents('php://input'), true);
if (!is_array($input)) {
    failWith('the body is not a JSON object');
}
try {
    $isAdded = RegistrationData::addUser(array(
        'firstname' => $input['firstname'],
        'lastname' => $input['lastname'],
        'email' => $input['email'],
        'password' => 'password',
        'code' => $input['code'],
        'location' => '',
        'hub' => $input['hub'],
        'confirm' => false,
    ));
} catch (Throwable $e) {
    // The image has no GD: addUser stops at the signature image, after the row the checks compare is written.
    $pilot = PilotData::getPilotByEmail($input['email']);
    if (!is_object($pilot)) {
        failWith('addUser failed: ' . get_class($e));
    }
    echo json_encode(array('pilotId' => intval($pilot->pilotid)));
    exit;
}
if ($isAdded !== true) {
    failWith('addUser failed: ' . RegistrationData::$error);
}
echo json_encode(array('pilotId' => intval(RegistrationData::$pilotid)));
