<?php
function siteURL()
{
    return sprintf(
        '%s://%s',
        isset($_SERVER['HTTPS']) && $_SERVER['HTTPS'] != 'off' ? 'https' : 'http',
        $_SERVER['SERVER_NAME']
    );
}

function pilotProfile(Database $database, array $pilot, $session, $expiry)
{
    $dbid = intval($pilot['pilotid']);
    $pilotid = $pilot['code'];
    $pilotnum = (string)($dbid + intval(pilotOffset));
    while (strlen($pilotnum) < pilotIDLength)
        $pilotnum = '0' . $pilotnum;
    $pilotid .= $pilotnum;

    $rank = $database->fetch('SELECT `rank` as name, rankimage FROM ' . dbPrefix . 'ranks WHERE rankid=?', array($pilot['rankid']));
    if ($rank === null || $rank === array())
        error(500, 'The rank for this pilot does not exist');
    $rank = $rank[0];

    $rankImage = null;
    if (strpos($rank['rankimage'], '/') === 0) {
        if (file_exists(webRoot . $rank['rankimage']))
            $rankImage = siteURL() . $rank['rankimage'];
    } else if ($rank['rankimage'] !== '') {
        $rankImage = $rank['rankimage'];
    }

    $avatar = null;
    $avatarFile = '/lib/avatars/' . $pilotid . '.png';
    if (file_exists(webRoot . $avatarFile))
        $avatar = siteURL() . $avatarFile;

    return array(
        'dbID' => $dbid,
        'pilotID' => $pilotid,
        'firstName' => $pilot['firstname'],
        'lastName' => $pilot['lastname'],
        'email' => $pilot['email'],
        'rank' => $rank['name'],
        'rankImage' => $rankImage,
        'rankLevel' => intval($pilot['ranklevel']),
        'avatar' => $avatar,
        'session' => $session,
        'expiry' => $expiry,
    );
}
