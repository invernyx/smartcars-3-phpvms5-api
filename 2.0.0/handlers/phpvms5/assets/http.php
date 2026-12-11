<?php
function sendJsonWithEtag($value)
{
    $body = json_encode($value);
    $etag = '"' . sha1($body) . '"';
    header('ETag: ' . $etag);
    if (isset($_SERVER['HTTP_IF_NONE_MATCH']) && is_string($_SERVER['HTTP_IF_NONE_MATCH'])) {
        foreach (explode(',', $_SERVER['HTTP_IF_NONE_MATCH']) as $tag) {
            $tag = trim($tag);
            if (strpos($tag, 'W/') === 0)
                $tag = substr($tag, 2);
            if ($tag === $etag) {
                http_response_code(304);
                return;
            }
        }
    }
    echo $body;
}
