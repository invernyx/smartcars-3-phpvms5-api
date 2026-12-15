<?php
require_once __DIR__ . '/../assets/pilot.php';

$database->execute('DELETE FROM smartCARS3_Sessions WHERE expiry < ?', array(time()));

if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}
if(!isset($_POST['session']))
{
    refuse(400, 'Session is a required field (type `string`)', 'invalid_request');
}
assertData($_POST, array('session' => 'string'));

$isToken = isTokenShaped($_POST['session']);
if(!$isToken && count(explode('.', $_POST['session'])) !== 3)
{
    refuse(400, 'The session provided was not in valid JWT format', 'invalid_request');
}
$session = findSession($database, $_POST['session']);
if($session === null)
{
    error(401, 'The session given was not valid');
}
$result = $session['pilot'];
$refusal = pilotRefusal($result);
if($refusal !== null)
{
    refuse($refusal[0], $refusal[1], $refusal[2]);
}

// A token is answered back, never swapped for a 7-day session: that would outlive its revoke.
if($isToken)
{
    echo(json_encode(pilotProfile($database, $result, $_POST['session'], tokenAnswerExpiry())));
    exit;
}
// A 1.0.x session is answered back until its own expiry: a new one would be exchangeable for a token.
if($session['isRaw'])
{
    echo(json_encode(pilotProfile($database, $result, $_POST['session'], $session['expiry'])));
    exit;
}
$issuedSession = issueSession($database, $result);
echo(json_encode(pilotProfile($database, $result, $issuedSession['session'], $issuedSession['expiry'])));
?>
