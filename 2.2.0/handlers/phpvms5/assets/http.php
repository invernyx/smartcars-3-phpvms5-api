<?php
function sendJsonWithEtag($value)
{
    $body = json_encode($value);
    if ($body === false) {
        error_log('smartCARS: the answer could not be encoded: ' . json_last_error_msg());
        error(500, 'The answer could not be encoded');
    }
    $etag = '"' . sha1($body) . '"';
    header('ETag: ' . $etag);
    if (isset($_SERVER['HTTP_IF_NONE_MATCH']) && is_string($_SERVER['HTTP_IF_NONE_MATCH'])) {
        foreach (explode(',', $_SERVER['HTTP_IF_NONE_MATCH']) as $tag) {
            $tag = trim($tag);
            if (strpos($tag, 'W/') === 0)
                $tag = substr($tag, 2);
            // Apache's mod_deflate (DeflateAlterETag AddSuffix) and mod_brotli send the tag with a suffix inside the quotes.
            $tag = preg_replace('/-(gzip|br|deflate)"$/', '"', $tag);
            if ($tag === $etag) {
                http_response_code(304);
                return;
            }
        }
    }
    echo $body;
}
