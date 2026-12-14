<?php
$news = $database->fetch('SELECT subject as title, body, postdate as postedAt, postedby as postedBy FROM ' . dbPrefix . 'news ORDER BY postdate DESC LIMIT 1');
if ($news === null)
    error(500, 'The news could not be read');
if ($news === array()) {
    echo (json_encode(array('title' => null, 'body' => null, 'postedAt' => null, 'postedBy' => null)));
    exit;
}
$news = $news[0];
if (trim($news['postedBy']) === '')
    $news['postedBy'] = null;
echo (json_encode($news));
