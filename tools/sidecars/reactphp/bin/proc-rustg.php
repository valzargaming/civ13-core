<?php

declare(strict_types=1);

require __DIR__ . '/../vendor/autoload.php';

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\PayloadTooLargeException;
use Civ13Core\Sidecars\ProcRustgFrameCodec;
use Civ13Core\Sidecars\ProcRustgWorker;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SidecarConfigException;
use React\EventLoop\Loop;
use React\Socket\ConnectionInterface;
use React\Socket\SocketServer;

$options = getopt('', ['transport::', 'host::', 'port::', 'token-file::']);
$transport = isset($options['transport']) ? (string) $options['transport'] : 'stdio';
$worker = new ProcRustgWorker();

if ($transport === 'stdio') {
    $codec = new ProcRustgFrameCodec();
    stream_set_blocking(STDIN, true);
    while (!feof(STDIN)) {
        $chunk = fread(STDIN, 65536);
        if ($chunk === false || $chunk === '') {
            break;
        }
        try {
            $frames = $codec->feed($chunk);
        } catch (PayloadTooLargeException) {
            fwrite(STDOUT, ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_ERR_LIMIT, 0, '{"ok":false,"error":"frame_too_large"}'));
            fflush(STDOUT);
            exit(1);
        } catch (InvalidRequestException) {
            fwrite(STDOUT, ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_ERR_INVALID, 0, '{"ok":false,"error":"invalid_frame"}'));
            fflush(STDOUT);
            exit(1);
        }

        foreach ($frames as $frame) {
            $reply = $worker->handle($frame['code'], $frame['req_id'], $frame['payload']);
            fwrite(STDOUT, ProcRustgFrameCodec::encodeFrame($reply['status'], $frame['req_id'], $reply['payload']));
            fflush(STDOUT);
        }
    }
    exit(0);
}

if ($transport !== 'tcp') {
    fwrite(STDERR, "Invalid --transport '{$transport}'; expected 'stdio' or 'tcp'.\n");
    exit(2);
}

$host = isset($options['host']) ? (string) $options['host'] : Security::LOOPBACK_HOST;
if ($host !== Security::LOOPBACK_HOST) {
    fwrite(STDERR, "Refusing non-loopback bind host: {$host}\n");
    exit(2);
}

$port = isset($options['port']) ? (int) $options['port'] : 0;
$tokenFile = isset($options['token-file']) ? (string) $options['token-file'] : '';
if ($port < 1 || $port > 65535 || $tokenFile === '') {
    fwrite(STDERR, "Usage: php bin/proc-rustg.php --transport tcp --port <1-65535> --token-file <path> [--host 127.0.0.1]\n");
    exit(2);
}

try {
    $expectedToken = Security::readTokenFile($tokenFile);
} catch (SidecarConfigException $e) {
    fwrite(STDERR, $e->getMessage() . "\n");
    exit(2);
}

$server = new SocketServer("{$host}:{$port}");
$server->on('connection', static function (ConnectionInterface $conn) use ($worker, $expectedToken): void {
    $remote = $conn->getRemoteAddress();
    $peerIp = is_string($remote) ? (string) parse_url($remote, PHP_URL_HOST) : null;
    if (!Security::isLoopbackPeer($peerIp)) {
        $conn->end(ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_ERR_INVALID, 0, '{"ok":false,"error":"forbidden"}'));
        return;
    }

    $codec = new ProcRustgFrameCodec();
    $authenticated = false;

    $conn->on('data', static function (string $chunk) use ($conn, $codec, $worker, $expectedToken, &$authenticated): void {
        try {
            $frames = $codec->feed($chunk);
        } catch (PayloadTooLargeException) {
            $conn->end(ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_ERR_LIMIT, 0, '{"ok":false,"error":"frame_too_large"}'));
            return;
        } catch (InvalidRequestException) {
            $conn->end(ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_ERR_INVALID, 0, '{"ok":false,"error":"invalid_frame"}'));
            return;
        }

        foreach ($frames as $frame) {
            if ($frame['code'] === ProcRustgFrameCodec::OP_AUTH) {
                if (Security::tokensEqual(trim($frame['payload']), $expectedToken)) {
                    $authenticated = true;
                    $conn->write(ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_OK, $frame['req_id'], '{"ok":true}'));
                } else {
                    $conn->end(ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_ERR_INVALID, $frame['req_id'], '{"ok":false,"error":"unauthorized"}'));
                    return;
                }
                continue;
            }

            if (!$authenticated) {
                $conn->end(ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::STATUS_ERR_INVALID, $frame['req_id'], '{"ok":false,"error":"unauthorized"}'));
                return;
            }

            $reply = $worker->handle($frame['code'], $frame['req_id'], $frame['payload']);
            $conn->write(ProcRustgFrameCodec::encodeFrame($reply['status'], $frame['req_id'], $reply['payload']));
        }
    });
});

Loop::get()->run();
