<?php

declare(strict_types=1);

require __DIR__ . '/../vendor/autoload.php';

use Civ13Core\Sidecars\GameServer\GameServer;
use Civ13Core\Sidecars\GameServer\TopicTcpServer;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SidecarConfigException;
use Civ13Core\Sidecars\SnapshotStore;
use React\EventLoop\Loop;

$options = getopt('', ['host::', 'port:', 'token-file:', 'snapshot-dir:', 'tick-ms::']);
$host = isset($options['host']) ? (string) $options['host'] : Security::LOOPBACK_HOST;
if ($host !== Security::LOOPBACK_HOST) {
    fwrite(STDERR, "Refusing non-loopback bind host: {$host}\n");
    exit(2);
}

$port = isset($options['port']) ? (int) $options['port'] : 0;
$tokenFile = isset($options['token-file']) ? (string) $options['token-file'] : '';
$snapshotDir = isset($options['snapshot-dir']) ? (string) $options['snapshot-dir'] : '';
$tickMs = isset($options['tick-ms']) ? (int) $options['tick-ms'] : 50;

if ($port < 1 || $port > 65535 || $tokenFile === '' || $snapshotDir === '' || $tickMs < 10) {
    fwrite(STDERR, "Usage: php bin/game-server.php --port <1-65535> --token-file <path> --snapshot-dir <dir> [--host 127.0.0.1] [--tick-ms 50]\n");
    exit(2);
}

try {
    $token = Security::readTokenFile($tokenFile);
    $store = new SnapshotStore($snapshotDir);
    $server = GameServer::createFresh($store);
    $loop = Loop::get();
    $topic = new TopicTcpServer($server, $token, $host, $port, $loop);
    $server->startLoop($loop, $tickMs / 1000.0);
} catch (SidecarConfigException $e) {
    fwrite(STDERR, $e->getMessage() . "\n");
    exit(2);
}

$loop->run();
$topic->close();
