<?php
require_once __DIR__ . '/../assets/pilot.php';
require_once __DIR__ . '/../assets/signin.php';

$database->execute('DELETE FROM smartCARS3_Sessions WHERE expiry < ?', array(time()));

if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}
if(!isset($_GET['username']))
{
    refuse(400, 'Username is a required parameter (type `string`)', 'invalid_request');
}
if(!isset($_POST['password']))
{
    refuse(400, 'Password is a required field (type `string`)', 'invalid_request');
}
assertData($_GET, array('username' => 'string'));
assertData($_POST, array('password' => 'string'));

if(strpos($_GET['username'], '@'))
{
    $result = $database->fetch('SELECT * FROM ' . dbPrefix . 'pilots WHERE email=?', array($_GET['username']));
}
else
{
    $result = $database->fetch('SELECT * FROM ' . dbPrefix . 'pilots WHERE pilotid=?', array($_GET['username']));
}
if($result === null)
{
    error(500, 'The pilot could not be read');
}
if($result === array())
{
    error(401, 'The username or password was not correct');
}
$result = $result[0];

if(isSignInLimited($database, $result['pilotid']))
{
    refuse(429, 'Too many sign-in attempts, try again in a minute', 'too_many_attempts');
}
if(!hash_equals((string)$result['password'], md5($_POST['password'] . $result['salt'])))
{
    recordFailedSignIn($database, $result['pilotid']);
    error(401, 'The username or password was not correct');
}
clearFailedSignIns($database, $result['pilotid']);

$refusal = pilotRefusal($result);
if($refusal !== null)
{
    refuse($refusal[0], $refusal[1], $refusal[2]);
}

$issuedSession = issueSession($database, $result);
echo(json_encode(pilotProfile($database, $result, $issuedSession['session'], $issuedSession['expiry'])));
?>
