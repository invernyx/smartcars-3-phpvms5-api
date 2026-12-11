<?php
$database->execute('DELETE FROM smartCARS3_Sessions WHERE expiry < ?', array(time()));

function getURL() {
    return sprintf(
        "%s://%s",
        isset($_SERVER['HTTPS']) && $_SERVER['HTTPS'] != 'off' ? 'https' : 'http',
        $_SERVER['SERVER_NAME']
    );
}

if($_SERVER['REQUEST_METHOD'] !== 'POST')
{
    error(405, 'POST request method expected, received a ' . $_SERVER['REQUEST_METHOD'] . ' request instead.');
}
if($_POST['session'] === null)
{
    error(400, 'Session is a required field (type `string`)');
}
assertData($_POST, array('session' => 'string'));

$session = explode('.', $_POST['session']);
if(count($session) !== 3)
{
    error(400, 'The session provided was not in valid JWT format');
}
$session[0] = json_decode(base64_decode(str_replace(array('-', '_', ''), array('+', '/', '='), $session[0])), true);
$session[1] = json_decode(base64_decode(str_replace(array('-', '_', ''), array('+', '/', '='), $session[1])), true);
if($session[0] === null || $session[1] === null)
{
    error(400, 'The session provided was not in valid JWT format');
}
if($session[0]['alg'] !== 'HS256' || $session[0]['typ'] !== 'JWT')
{
    error(401, 'The session given was not signed by this website');
}
if($session[1]['sub'] === null || $session[1]['exp'] === null)
{
    error(401, 'The session given was not signed by this website');
}
$result = findSessionPilot($database, $_POST['session']);
if($result === null)
{
    error(401, 'The session given was not valid');
}

$issuedSession = issueSession($database, $result);
$jwt = $issuedSession['session'];
$expiry = $issuedSession['expiry'];

$dbid = intval($result['pilotid']);
$pilotid = $result['code'];
$pilotnum = (string)($dbid + intval(pilotOffset));
while(strlen($pilotnum) < pilotIDLength)
{
    $pilotnum = '0' . $pilotnum;
}
$pilotid .= $pilotnum;

$rank = $database->fetch('SELECT `rank` as name, rankimage FROM ' . dbPrefix . 'ranks WHERE rankid=?', array($result['rankid']));
if($rank === array())
{
    error(500, 'The rank for this pilot does not exist');
}
$rank = $rank[0];

$rankImage = null;
if(strpos($rank['rankimage'], '/') === 0)
{
    if(file_exists(webRoot . $rank['rankimage']))
    {
        $rankImage = getURL() . $rank['rankimage'];
    }
}
else if ($rank['rankimage'] !== '') {
    $rankImage = $rank['rankimage'];
}

$avatar = null;
$avatarFile = '/lib/avatars/' . $pilotid . '.png';
if(file_exists(webRoot . $avatarFile))
{
    $avatar = getURL() . $avatarFile;
}

echo(json_encode(array(
    'dbID' => $dbid,    
    'pilotID' => $pilotid,
    'firstName' => $result['firstname'],
    'lastName' => $result['lastname'],
    'email' => $result['email'],
    'rank' => $rank['name'],
    'rankImage' => $rankImage,
    'rankLevel' => intval($result['ranklevel']),
    'avatar' => $avatar,
    'session' => $jwt,
    'expiry' => $expiry,
)));
?>
