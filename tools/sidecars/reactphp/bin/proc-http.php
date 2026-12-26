<?php

declare(strict_types=1);

require __DIR__ . '/../vendor/autoload.php';

use Civ13Core\Sidecars\ProcHttpHandler;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SidecarConfigException;
use React\EventLoop\Loop;
use React\Http\Browser;
use React\Http\HttpServer;
use React\Http\Middleware\RequestBodyBufferMiddleware;
use React\Socket\SocketServer;

$options = getopt('', ['host::', 'port:', 'token-file:', 'mode::', 'outbox::', 'max-bytes::']);
$host = isset($options['host']) ? (string) $options['host'] : Security::LOOPBACK_HOST;
if ($host !== Security::LOOPBACK_HOST) {
    fwrite(STDERR, "Refusing non-loopback bind host: {$host}\n");
    exit(2);
}

$port = isset($options['port']) ? (int) $options['port'] : 0;
$tokenFile = isset($options['token-file']) ? (string) $options['token-file'] : '';
$mode = isset($options['mode']) ? (string) $options['mode'] : 'sink';
$outbox = isset($options['outbox']) ? (string) $options['outbox'] : null;
$maxBytes = isset($options['max-bytes']) ? (int) $options['max-bytes'] : Security::DEFAULT_MAX_PAYLOAD_BYTES;

if ($port < 1 || $port > 65535 || $tokenFile === '') {
    fwrite(STDERR, "Usage: php bin/proc-http.php --port <1-65535> --token-file <path> [--mode sink|live] [--outbox <path>] [--host 127.0.0.1] [--max-bytes <n>]\n");
    exit(2);
}

$transport = null;
if ($mode === 'live') {
    $transport = static function (string $method, string $url, array $headers, string $body, int $timeoutMs) {
        $browser = (new Browser())->withTimeout(max(0.1, $timeoutMs / 1000.0))->withRejectErrorResponse(false);

        return $browser->request($method, $url, $headers, $body)->then(
            static fn ($response): array => [
                'status' => $response->getStatusCode(),
                'body' => (string) $response->getBody(),
            ]
        );
    };
}

try {
    $token = Security::readTokenFile($tokenFile);
    $handler = new ProcHttpHandler($token, $mode, $outbox, $transport, $maxBytes);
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
