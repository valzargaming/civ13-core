<?php

declare(strict_types=1);

/*
 * Civ13 ReactPHP sidecar launcher for `mtgpocket-server` (127.0.0.1:45304).
 *
 * Delegates execution to the configured `--entrypoint` (e.g.
 * `../DiscordPHP-MTGPocket/bin/mtgpocket-server.php`) after enforcing
 * loopback-only host and symlink-free path checks via {@see Security}.
 */

$loader = require __DIR__ . '/../vendor/autoload.php';
$loader->addPsr4('Civ13Core\\Sidecars\\', dirname(__DIR__) . '/src/', true);

use Civ13Core\Sidecars\Security;

$options = getopt('', ['host:', 'port:', 'db:', 'token-file:', 'entrypoint:', 'verifier-url:']);
$host = isset($options['host']) && is_string($options['host']) ? $options['host'] : Security::LOOPBACK_HOST;
$port = isset($options['port']) && is_string($options['port']) ? (int) $options['port'] : 45304;
$db = isset($options['db']) && is_string($options['db']) ? $options['db'] : '';
$tokenFile = isset($options['token-file']) && is_string($options['token-file']) ? $options['token-file'] : '';
$entrypoint = isset($options['entrypoint']) && is_string($options['entrypoint']) ? $options['entrypoint'] : '';
$verifierUrl = isset($options['verifier-url']) && is_string($options['verifier-url']) ? $options['verifier-url'] : '';

if ($host !== Security::LOOPBACK_HOST || $port < 1024 || $port > 65535 || $db === '' || $tokenFile === '' || $entrypoint === '') {
    fwrite(STDERR, "Usage: php bin/mtgpocket.php --host 127.0.0.1 --port 45304 --db <sqlite> --token-file <path> --entrypoint <mtgpocket-server.php> [--verifier-url <url>]\n");
    exit(2);
}

Security::rejectSymlinks($db, true);
Security::rejectSymlinks($tokenFile, false);
Security::rejectSymlinks($entrypoint, false);
Security::readTokenFile($tokenFile);

if (!is_file($entrypoint)) {
    fwrite(STDERR, "MTGPocket server entrypoint not found: {$entrypoint}\n");
    exit(2);
}

$cmd = [
    PHP_BINARY,
    $entrypoint,
    '--host', $host,
    '--port', (string) $port,
    '--db', $db,
    '--token-file', $tokenFile,
];
if ($verifierUrl !== '') {
    $cmd[] = '--verifier-url';
    $cmd[] = $verifierUrl;
}

$proc = proc_open($cmd, [0 => STDIN, 1 => STDOUT, 2 => STDERR], $pipes);
if (!is_resource($proc)) {
    fwrite(STDERR, "Failed to launch mtgpocket entrypoint: {$entrypoint}\n");
    exit(1);
}

exit(proc_close($proc));
