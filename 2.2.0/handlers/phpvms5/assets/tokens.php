<?php
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/locks.php';

// A token is 32 random bytes, so its plain SHA-256 cannot be searched back. Each row holds the pilot's
// saltFingerprint at issue: phpVMS 5 writes a new password and salt on a password change, which ends every
// token of that pilot as it ends the sessions. A device token nothing used for 90 days ends too; the link
// token smartCARS keeps for the pilot is presented only when a new device signs in, so it never idles out.
define('TOKEN_PREFIX', 'sct_');
define('TOKEN_RANDOM_BYTES', 32);
define('TOKEN_SHAPE_PATTERN', '/^sct_[A-Za-z0-9_-]{43}\z/');
define('TOKEN_TABLE', 'smartCARS3_Tokens');
define('TOKEN_MAX_DEVICE_TOKENS', 20);
define('TOKEN_IDLE_SECONDS', 90 * 86400);
define('TOKEN_TOUCH_INTERVAL_SECONDS', 86400);
define('TOKEN_HOUSEKEEPING_NAME', 'idleTokens');
define('TOKEN_HOUSEKEEPING_INTERVAL_SECONDS', 3600);
define('TOKEN_LOCK_TIMEOUT_SECONDS', 10);
define('TOKEN_API_KEY_MAX_BYTES', 255);
define('TOKEN_DEVICE_ID_PATTERN', '/^[A-Za-z0-9_-]{1,64}\z/');
define('TOKEN_API_KEY_REFUSED_PATTERN', '/[\x00-\x1f\x7f]/');
define('TOKEN_KEY_TOKEN', 'token');
define('TOKEN_KEY_API_KEY', 'apiKey');
define('TOKEN_KEY_DEVICE_ID', 'deviceId');

class TokenStoreException extends RuntimeException
{
}

function generateToken()
{
    return TOKEN_PREFIX . rtrim(strtr(base64_encode(random_bytes(TOKEN_RANDOM_BYTES)), '+/', '-_'), '=');
}

function isTokenShaped($value)
{
    return is_string($value) && preg_match(TOKEN_SHAPE_PATTERN, $value) === 1;
}

function tokenHash($token)
{
    return hash('sha256', $token);
}

// Database::fetch answers null for a failed statement, and both it and execute throw when the statement
// cannot be prepared: either way the token request fails rather than reading a failure as "no token".
function tokenStoreFetch(Database $database, $statement, array $parameters)
{
    $rows = $database->fetch($statement, $parameters);
    if (!is_array($rows))
        throw new TokenStoreException('A token statement failed');
    return $rows;
}

function tokenStoreExecute(Database $database, $statement, array $parameters)
{
    $result = $database->execute($statement, $parameters);
    if ($result instanceof Exception)
        throw $result;
    if ($result !== true)
        throw new TokenStoreException('A token statement failed');
}

/**
 * The class of a failure and its SQLSTATE: the message of a database error carries its statement, which
 * can hold a token's hash or a session.
 */
function describeTokenFailure($failure)
{
    $description = get_class($failure);
    if ($failure instanceof PDOException && is_string($failure->getCode()) && $failure->getCode() !== '')
        $description .= ' SQLSTATE ' . $failure->getCode();
    return $description;
}

function tokenLastUse(array $row)
{
    return $row['lastUsedAt'] !== null ? intval($row['lastUsedAt']) : intval($row['createdAt']);
}

function isTokenRowIdle(array $row, $now)
{
    return intval($row['isLink']) !== 1 && tokenLastUse($row) <= $now - TOKEN_IDLE_SECONDS;
}

// A token has no fixed end: the expiry answered with one is when it would idle out were it not used again.
function tokenAnswerExpiry()
{
    return time() + TOKEN_IDLE_SECONDS;
}

function tokenPilot(Database $database, $token)
{
    if (!isTokenShaped($token))
        return null;
    // Read before the setting: with the database down this throws, where an off switch would sign the device out.
    $rows = tokenStoreFetch($database, 'SELECT pilotID, isLink, saltFingerprint, createdAt, lastUsedAt FROM ' . TOKEN_TABLE . ' WHERE tokenHash = ?', array(tokenHash($token)));
    if ($rows === array())
        return null;
    cleanIdleTokens($database);
    if (!tokensEnabled())
        return null;
    $row = $rows[0];
    $now = time();
    if (isTokenRowIdle($row, $now))
        return null;
    $pilots = tokenStoreFetch($database, 'SELECT * FROM ' . dbPrefix . 'pilots WHERE pilotid = ?', array(intval($row['pilotID'])));
    if ($pilots === array())
        return null;
    $pilot = $pilots[0];
    if (!hash_equals(saltFingerprint($pilot), (string) $row['saltFingerprint']))
        return null;
    if ($row['lastUsedAt'] === null || $now - intval($row['lastUsedAt']) >= TOKEN_TOUCH_INTERVAL_SECONDS)
        touchToken($database, $token, $now);
    return $pilot;
}

function touchToken(Database $database, $token, $now)
{
    try {
        tokenStoreExecute($database, 'UPDATE ' . TOKEN_TABLE . ' SET lastUsedAt = ? WHERE tokenHash = ?', array($now, tokenHash($token)));
    } catch (Throwable $e) {
        // The pilot proved the token: a last use that cannot be written must not sign the device out.
        error_log('smartCARS: a token last use was not written: ' . describeTokenFailure($e));
    }
}

/**
 * A new token for the pilot, replacing the one of the same device. The caller has proved the pilot (a live
 * token or a live session) and checked the pilot may sign in; the token is bound to the password and salt
 * that proof was read under, so a password changed meanwhile leaves it unusable.
 */
function issueToken(Database $database, array $pilot, $deviceReference, $isLink)
{
    $pilotId = intval($pilot['pilotid']);
    $token = generateToken();
    $lockName = moduleLockName('tokens_' . $pilotId);
    $lock = tokenStoreFetch($database, 'SELECT GET_LOCK(?, ?) AS isObtained', array($lockName, TOKEN_LOCK_TIMEOUT_SECONDS));
    if (intval($lock[0]['isObtained']) !== 1)
        throw new TokenStoreException('The token lock was not obtained');
    try {
        $database->beginTransaction();
        if ($deviceReference !== null)
            tokenStoreExecute($database, 'DELETE FROM ' . TOKEN_TABLE . ' WHERE pilotID = ? AND deviceReference = ?', array($pilotId, $deviceReference));
        // Trimmed before the insert, so the token answered is never the one the cap removes, whatever the
        // other rows' createdAt says. The link token is neither counted nor removed: without it smartCARS
        // could issue no token for the pilot's next device.
        if (!$isLink) {
            $deviceTokens = tokenStoreFetch($database, 'SELECT tokenHash FROM ' . TOKEN_TABLE . ' WHERE pilotID = ? AND isLink = 0 ORDER BY createdAt DESC, tokenHash DESC', array($pilotId));
            foreach (array_slice($deviceTokens, TOKEN_MAX_DEVICE_TOKENS - 1) as $excess)
                tokenStoreExecute($database, 'DELETE FROM ' . TOKEN_TABLE . ' WHERE tokenHash = ?', array($excess['tokenHash']));
        }
        tokenStoreExecute(
            $database,
            'INSERT INTO ' . TOKEN_TABLE . ' (tokenHash, pilotID, deviceReference, isLink, saltFingerprint, createdAt) VALUES (?, ?, ?, ?, ?, ?)',
            array(tokenHash($token), $pilotId, $deviceReference === null ? '' : $deviceReference, $isLink ? 1 : 0, saltFingerprint($pilot), time())
        );
        $database->commit();
    } catch (Throwable $e) {
        rollBackTokenIssue($database);
        throw $e;
    } finally {
        try {
            $database->fetch('SELECT RELEASE_LOCK(?)', array($lockName));
        } catch (Throwable $e) {
            // MySQL frees the lock with the connection at the end of the request anyway.
            error_log('smartCARS: the token lock could not be released: ' . describeTokenFailure($e));
        }
    }
    cleanIdleTokens($database);
    return $token;
}

function rollBackTokenIssue(Database $database)
{
    try {
        $database->rollBack();
    } catch (Throwable $e) {
        // No transaction was open, or the connection is gone: MySQL rolls an open one back when it closes.
        error_log('smartCARS: a token issue could not be rolled back: ' . describeTokenFailure($e));
    }
}

function revokeToken(Database $database, $token)
{
    tokenStoreExecute($database, 'DELETE FROM ' . TOKEN_TABLE . ' WHERE tokenHash = ?', array(tokenHash($token)));
}

// phpVMS 5 has no cron: the token checks and issues delete the idle device tokens, at most once an hour.
function cleanIdleTokens(Database $database)
{
    $now = time();
    try {
        $runs = tokenStoreFetch($database, 'SELECT ranAt FROM smartCARS3_Housekeeping WHERE name = ?', array(TOKEN_HOUSEKEEPING_NAME));
        if ($runs !== array() && intval($runs[0]['ranAt']) > $now - TOKEN_HOUSEKEEPING_INTERVAL_SECONDS)
            return;
        tokenStoreExecute($database, 'REPLACE INTO smartCARS3_Housekeeping (name, ranAt) VALUES (?, ?)', array(TOKEN_HOUSEKEEPING_NAME, $now));
        $cutoff = $now - TOKEN_IDLE_SECONDS;
        tokenStoreExecute(
            $database,
            'DELETE FROM ' . TOKEN_TABLE . ' WHERE isLink = 0 AND ((lastUsedAt IS NOT NULL AND lastUsedAt <= ?) OR (lastUsedAt IS NULL AND createdAt <= ?))',
            array($cutoff, $cutoff)
        );
    } catch (Throwable $e) {
        // An idle token is refused when presented whether or not it was deleted, so the request goes on.
        error_log('smartCARS: the idle tokens could not be deleted: ' . describeTokenFailure($e));
    }
}

// ---------------------------------------------------------------------------
// Signed token requests
// ---------------------------------------------------------------------------

/**
 * False when the body was not read as its text wrote it: the signed body decodes a number past the
 * integers as its digits in a string, which would pass for a session or a device made of digits.
 */
function isTokenBodyReadAsSent(array $body, $rawBody)
{
    return is_string($rawBody) && json_decode($rawBody, true) === $body;
}

// Any key but these refuses the whole body, so a request can never name the pilot it wants a token for.
function hasOnlyTokenKeys(array $body, $requiredKey, $isDeviceIdAllowed)
{
    if (!array_key_exists($requiredKey, $body))
        return false;
    foreach (array_keys($body) as $key) {
        if ($key !== $requiredKey && !($isDeviceIdAllowed && $key === TOKEN_KEY_DEVICE_ID))
            return false;
    }
    return true;
}

function withTokenDeviceId(array $input, array $body)
{
    $deviceId = isset($body[TOKEN_KEY_DEVICE_ID]) ? $body[TOKEN_KEY_DEVICE_ID] : null;
    if ($deviceId !== null && (!is_string($deviceId) || preg_match(TOKEN_DEVICE_ID_PATTERN, $deviceId) !== 1))
        return null;
    $input[TOKEN_KEY_DEVICE_ID] = $deviceId;
    return $input;
}

function isTokenApiKey($value)
{
    return is_string($value)
        && $value !== ''
        && strlen($value) <= TOKEN_API_KEY_MAX_BYTES
        && preg_match(TOKEN_API_KEY_REFUSED_PATTERN, $value) !== 1;
}

function parseTokenInput(array $body)
{
    if (!hasOnlyTokenKeys($body, TOKEN_KEY_TOKEN, true) || !isTokenShaped($body[TOKEN_KEY_TOKEN]))
        return null;
    return withTokenDeviceId(array(TOKEN_KEY_TOKEN => $body[TOKEN_KEY_TOKEN]), $body);
}

function parseExchangeInput(array $body)
{
    if (!hasOnlyTokenKeys($body, TOKEN_KEY_API_KEY, true) || !isTokenApiKey($body[TOKEN_KEY_API_KEY]))
        return null;
    return withTokenDeviceId(array(TOKEN_KEY_API_KEY => $body[TOKEN_KEY_API_KEY]), $body);
}

function parseRevokeInput(array $body)
{
    if (!hasOnlyTokenKeys($body, TOKEN_KEY_TOKEN, false) || !isTokenShaped($body[TOKEN_KEY_TOKEN]))
        return null;
    return array(TOKEN_KEY_TOKEN => $body[TOKEN_KEY_TOKEN]);
}

function signedTokenInput(array $signedBody, $signedRawBody, callable $parse)
{
    if (!isTokenBodyReadAsSent($signedBody, $signedRawBody))
        refuseInvalidTokenRequest();
    $input = $parse($signedBody);
    if ($input === null)
        refuseInvalidTokenRequest();
    return $input;
}

function refuseInvalidTokenRequest()
{
    refuse(400, 'Invalid request', 'invalid_request');
}

function refuseTokenFailed($failure)
{
    error_log('smartCARS token request failed: ' . describeTokenFailure($failure));
    refuse(500, 'The request failed, try again later', 'token_failed');
}

/**
 * Answers the token for the pilot $findPilot proves from the request, or the refusal, in phpVMS 7's order.
 * The setting is checked first: a request signed while tokens were on can still arrive after they went off.
 */
function answerTokenIssue(Database $database, array $signedBody, $signedRawBody, callable $parse, callable $findPilot, $isLink)
{
    if (!tokensEnabled())
        refuse(403, 'smartCARS tokens are switched off at this VA', 'tokens_disabled');
    $input = signedTokenInput($signedBody, $signedRawBody, $parse);
    try {
        $pilot = $findPilot($input);
    } catch (Throwable $e) {
        refuseTokenFailed($e);
    }
    if ($pilot === null)
        refuse(401, 'Invalid Token', 'invalid_token');
    $refusal = pilotRefusal($pilot);
    if ($refusal !== null)
        refuse($refusal[0], $refusal[1], $refusal[2]);
    try {
        $token = issueToken($database, $pilot, $input[TOKEN_KEY_DEVICE_ID], $isLink);
    } catch (Throwable $e) {
        refuseTokenFailed($e);
    }
    echo json_encode(array('pilotId' => intval($pilot['pilotid']), 'token' => $token));
}
