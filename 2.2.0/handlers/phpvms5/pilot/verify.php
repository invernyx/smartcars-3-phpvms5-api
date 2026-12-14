<?php
require_once __DIR__ . '/../assets/pilot.php';

function refuseVerify()
{
    http_response_code(401);
    exit;
}

$database->execute('DELETE FROM smartCARS3_Sessions WHERE expiry < ?', array(time()));

if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}
if(!isset($_POST['session']) || !is_string($_POST['session']))
{
    refuseVerify();
}
if(isTokenShaped($_POST['session']))
{
    $expiry = tokenAnswerExpiry();
}
else
{
    $session = explode('.', $_POST['session']);
    if(count($session) !== 3)
    {
        refuseVerify();
    }
    $payload = json_decode(base64_decode(strtr($session[1], '-_', '+/')), true);
    if(!is_array($payload) || !isset($payload['exp']) || !is_int($payload['exp']))
    {
        refuseVerify();
    }
    $expiry = $payload['exp'];
}
$result = findSessionPilot($database, $_POST['session']);
if($result === null || pilotRefusal($result) !== null)
{
    refuseVerify();
}

echo(json_encode(pilotProfile($database, $result, $_POST['session'], $expiry)));
?>
