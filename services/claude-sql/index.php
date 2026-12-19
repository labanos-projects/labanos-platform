<?php
// claude-sql — admin SQL endpoint for Claude, for every app database on Cloud SQL (labanos-platform).
// Successor of investtracker's labanos.dk/sql.php (one.com), same request/response, plus "db":
//
// Request:  POST https://claude-sql-….run.app/
//           Authorization: Bearer <claude-sql-token from Secret Manager>
//           Body: { "db": "cellar_prod", "sql": "SELECT ...", "params": [optional] }
//           db = one of ALLOWED_DBS (default cellar_prod). Unqualified table names resolve in that database.
// Response: { "rows": [...], "row_count": N, "duration_ms": N } or { "affected_rows": N, "last_insert_id": N, ... }
//
// Logs every query (without parameter values). Blocks DDL and privilege changes; schema changes go through each app's
// migrations + a PR. Writes are allowed — Claude shows a preview and waits for Peter's "yes" first (his rule).

const ALLOWED_DBS = ['cellar_prod', 'cellar_staging', 'investtracker_prod', 'investtracker_staging',
    'di_prod', 'di_staging', 'core_prod', 'core_staging'];

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    http_response_code(405);
    echo json_encode(['error' => 'Method not allowed; POST a JSON body', 'databases' => ALLOWED_DBS]);
    exit;
}

$TOKEN = (string) getenv('CLAUDE_SQL_TOKEN');
function get_auth_header() {
    if (!empty($_SERVER['HTTP_AUTHORIZATION']))          return $_SERVER['HTTP_AUTHORIZATION'];
    if (!empty($_SERVER['REDIRECT_HTTP_AUTHORIZATION'])) return $_SERVER['REDIRECT_HTTP_AUTHORIZATION'];
    if (function_exists('getallheaders')) {
        foreach (getallheaders() as $k => $v) {
            if (strtolower($k) === 'authorization') return $v;
        }
    }
    return '';
}

// Constant-time token comparison.
$auth = get_auth_header();
if (!preg_match('/^Bearer\s+(.+)$/', $auth, $m)
    || strlen($TOKEN) < 32 || !hash_equals($TOKEN, trim($m[1]))) {
    http_response_code(401);
    echo json_encode(['error' => 'Unauthorized']);
    exit;
}

// Parse body.
$raw  = file_get_contents('php://input');
$body = json_decode($raw, true);
if (!is_array($body) || !isset($body['sql']) || !is_string($body['sql']) || trim($body['sql']) === '') {
    http_response_code(400);
    echo json_encode(['error' => 'Body must be JSON: {"sql": "...", "params": []}']);
    exit;
}
$sql    = $body['sql'];
$params = (isset($body['params']) && is_array($body['params'])) ? $body['params'] : [];
$db     = isset($body['db']) && is_string($body['db']) ? $body['db'] : 'cellar_prod';
if (!in_array($db, ALLOWED_DBS, true)) {
    http_response_code(400);
    echo json_encode(['error' => "Unknown db '$db'", 'databases' => ALLOWED_DBS]);
    exit;
}

// Soft DDL guard. Real defense is the dedicated MySQL user's grants;
// this just trips obvious destructive statements before they hit the DB.
$check = strtolower($sql);
$blocked = ['drop ', 'truncate ', 'alter ', 'grant ', 'revoke ', 'create user', 'drop user'];
foreach ($blocked as $kw) {
    if (strpos($check, $kw) !== false) {
        http_response_code(403);
        echo json_encode(['error' => "Statements containing '" . trim($kw) . "' are not allowed here. Schema changes go through the app's migrations and a PR."]);
        exit;
    }
}

// DB credentials injected by deploy.
define('DB_HOST', '%%DB_HOST%%');
define('DB_NAME', '%%DB_NAME%%');
define('DB_USER', '%%DB_USER%%');
try {
    $pdo = new PDO('mysql:unix_socket=' . getenv('DB_SOCKET') . ";dbname=$db;charset=utf8mb4",
        getenv('DB_USER') ?: 'claude', (string) getenv('DB_PASS'),
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC]);
} catch (Exception $e) {
    http_response_code(500);
    echo json_encode(['error' => 'DB connection failed']);
    exit;
}

// Audit: log the SQL (not param values — those may carry sensitive data).
error_log(sprintf(
    'CLAUDE_SQL_AUDIT ip=%s db=%s sql=%s',
    $_SERVER['REMOTE_ADDR'] ?? '-', $db,
    str_replace(["\n", "\r"], ' ', $sql)
));

$start = microtime(true);
try {
    $stmt = $pdo->prepare($sql);
    $stmt->execute($params);

    $is_read = (bool) preg_match('/^\s*(select|show|describe|desc|explain|with)\b/i', $sql);

    if ($is_read) {
        $rows = $stmt->fetchAll();
        echo json_encode([
            'rows'        => $rows,
            'row_count'   => count($rows),
            'duration_ms' => (int) round((microtime(true) - $start) * 1000),
        ]);
    } else {
        echo json_encode([
            'affected_rows'  => $stmt->rowCount(),
            'last_insert_id' => (int) $pdo->lastInsertId(),
            'duration_ms'    => (int) round((microtime(true) - $start) * 1000),
        ]);
    }
} catch (Exception $e) {
    http_response_code(400);
    echo json_encode(['error' => $e->getMessage()]);
}
