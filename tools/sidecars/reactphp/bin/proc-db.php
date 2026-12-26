<?php

declare(strict_types=1);

require __DIR__ . '/../vendor/autoload.php';

use Civ13Core\Sidecars\ProcDbHandler;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SidecarConfigException;
use Civ13Core\Sidecars\SqliteObjectStore;
use React\EventLoop\Loop;
use React\Http\HttpServer;
use React\Http\Middleware\RequestBodyBufferMiddleware;
use React\Socket\SocketServer;

$options = getopt('', ['host::', 'port:', 'db:', 'token-file:', 'max-bytes::']);
$host = isset($options['host']) ? (string) $options['host'] : Security::LOOPBACK_HOST;
if ($host !== Security::LOOPBACK_HOST) {
    fwrite(STDERR, "Refusing non-loopback bind host: {$host}\n");
    exit(2);
}

$port = isset($options['port']) ? (int) $options['port'] : 0;
$dbPath = isset($options['db']) ? (string) $options['db'] : '';
$tokenFile = isset($options['token-file']) ? (string) $options['token-file'] : '';
$maxBytes = isset($options['max-bytes']) ? (int) $options['max-bytes'] : Security::DEFAULT_MAX_PAYLOAD_BYTES;

if ($port < 1 || $port > 65535 || $dbPath === '' || $tokenFile === '') {
    fwrite(STDERR, "Usage: php bin/proc-db.php --port <1-65535> --db <path> --token-file <path> [--host 127.0.0.1] [--max-bytes <n>]\n");
    exit(2);
}

try {
    $token = Security::readTokenFile($tokenFile);
    $store = new SqliteObjectStore($dbPath);
    $handler = new ProcDbHandler($store, $token, $maxBytes);
} catch (SidecarConfigException $e) {
    fwrite(STDERR, $e->getMessage() . "\n");
    exit(2);
}

$server = new HttpServer(
    new RequestBodyBufferMiddleware($maxBytes),
    $handler
);
$socket = new SocketServer("{$host}:{$port}");
$server->listen($socket);

Loop::get()->run();
