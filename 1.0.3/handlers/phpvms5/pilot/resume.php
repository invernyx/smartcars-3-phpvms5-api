<?php
require_once __DIR__ . '/../assets/pilot.php';

$database->execute('DELETE FROM smartCARS3_Sessions WHERE expiry < ?', array(time()));

if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}
if(!isset($_POST['session']))
{
    error(400, 'Session is a required field (type `string`)');
}
assertData($_POST, array('session' => 'string'));

if(count(explode('.', $_POST['session'])) !== 3)
{
    error(400, 'The session provided was not in valid JWT format');
}
$result = findSessionPilot($database, $_POST['session']);
if($result === null)
{
    error(401, 'The session given was not valid');
}
$refusal = pilotRefusal($result);
if($refusal !== null)
{
    refuse($refusal[0], $refusal[1], $refusal[2]);
}

$issuedSession = issueSession($database, $result);
echo(json_encode(pilotProfile($database, $result, $issuedSession['session'], $issuedSession['expiry'])));
?>
