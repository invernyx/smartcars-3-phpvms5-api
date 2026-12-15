<?php
define('CLIENT_NAME_PREFIX', 'smartCARS ');
define('CLIENT_NAME_DEFAULT', 'smartCARS 3');
define('CLIENT_VERSIONED_MIN_MAJOR', 4);
define('USER_AGENT_VERSION_PATTERN', '#^smartCARS/(\d+)#');
define('USER_AGENT_COMMENT_PATTERN', '#^smartCARS/\d+\S*\s+\(([A-Za-z0-9][A-Za-z0-9 ._-]{0,19})\)#');

function clientMajorVersion($userAgent)
{
    if (!is_string($userAgent) || preg_match(USER_AGENT_VERSION_PATTERN, $userAgent, $matches) !== 1)
        return null;
    return intval($matches[1]);
}

function isSmartCarsFourOrLater($userAgent)
{
    $major = clientMajorVersion($userAgent);
    return $major !== null && $major >= CLIENT_VERSIONED_MIN_MAJOR;
}

function clientName($userAgent, $maxLength)
{
    if (!isSmartCarsFourOrLater($userAgent))
        return CLIENT_NAME_DEFAULT;
    $name = CLIENT_NAME_PREFIX . clientMajorVersion($userAgent);
    if (preg_match(USER_AGENT_COMMENT_PATTERN, $userAgent, $matches) !== 1)
        return $name;
    $roomForComment = $maxLength - strlen($name) - strlen(' ()');
    if ($roomForComment < 1)
        return $name;
    $comment = rtrim(substr(rtrim($matches[1]), 0, $roomForComment));
    return $comment === '' ? $name : $name . ' (' . $comment . ')';
}
