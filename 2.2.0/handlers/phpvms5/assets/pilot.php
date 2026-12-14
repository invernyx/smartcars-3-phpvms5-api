<?php
function siteURL()
{
    return sprintf(
        '%s://%s',
        isset($_SERVER['HTTPS']) && $_SERVER['HTTPS'] != 'off' ? 'https' : 'http',
        $_SERVER['SERVER_NAME']
    );
}

define('PILOT_EXTENSIONS_MAX_BYTES', 16384);

function pilotExtensions(Database $database, $pilotId)
{
    $values = $database->fetch('SELECT f.title, v.value FROM ' . dbPrefix . 'fieldvalues AS v INNER JOIN ' . dbPrefix . 'customfields AS f ON f.fieldid = v.fieldid WHERE v.pilotid = ? AND v.value IS NOT NULL AND v.value <> \'\' ORDER BY f.fieldid', array($pilotId));
    if ($values === null) {
        error_log('smartCARS: the custom fields of pilot ' . intval($pilotId) . ' could not be read');
        return null;
    }
    $fields = array();
    foreach ($values as $value)
        $fields[$value['title']] = $value['value'];
    if ($fields === array())
        return null;
    // An object even when every title is numeric, which json_encode would turn into a list.
    $extensions = array('fields' => (object) $fields);
    $json = json_encode($extensions);
    if ($json === false) {
        error_log('smartCARS: the custom fields of pilot ' . intval($pilotId) . ' could not be encoded: ' . json_last_error_msg());
        return null;
    }
    return strlen($json) > PILOT_EXTENSIONS_MAX_BYTES ? null : $extensions;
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

    $profile = array(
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
    $extensions = pilotExtensions($database, $dbid);
    if ($extensions !== null)
        $profile['extensions'] = $extensions;
    return $profile;
}
