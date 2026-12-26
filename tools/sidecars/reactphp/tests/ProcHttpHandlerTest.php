<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\ProcHttpHandler;
use PHPUnit\Framework\TestCase;
use React\Http\Message\ServerRequest;
use React\Promise\PromiseInterface;
use function React\Promise\resolve;

final class ProcHttpHandlerTest extends TestCase
{
    private const TOKEN = 'fedcba9876543210fedcba9876543210';

    private string $tempDir;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_prochttp_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
    }

    protected function tearDown(): void
    {
        $this->removeTree($this->tempDir);
    }

    public function testSinkModeRecordsOutboxWithoutNetwork(): void
    {
        $outbox = $this->tempDir . DIRECTORY_SEPARATOR . 'http_outbox.jsonl';
        $handler = new ProcHttpHandler(self::TOKEN, 'sink', $outbox);

        $health = $handler(new ServerRequest('GET', 'http://127.0.0.1/health', [], '', '1.1', ['REMOTE_ADDR' => '127.0.0.1']));
        self::assertSame(200, $health->getStatusCode());
        self::assertSame(['ok' => true, 'service' => 'core_proc_http', 'mode' => 'sink'], json_decode((string) $health->getBody(), true));

        $payload = json_encode(['method' => 'POST', 'url' => 'https://example.invalid/webhook', 'body' => '{"msg":"hi"}'], JSON_THROW_ON_ERROR);
        $resp = $handler(new ServerRequest(
            'POST',
            'http://127.0.0.1/request',
            ['X-Service-Token' => self::TOKEN, 'Content-Length' => (string) strlen($payload)],
            $payload,
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(200, $resp->getStatusCode());
        self::assertSame(['ok' => true, 'stubbed' => true, 'status' => 200, 'body' => ''], json_decode((string) $resp->getBody(), true));

        $lines = file($outbox, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
        self::assertCount(1, $lines);
        $record = json_decode($lines[0], true);
        self::assertSame('POST', $record['method']);
        self::assertSame('https://example.invalid/webhook', $record['url']);
        self::assertSame(12, $record['body_bytes']);
    }

    public function testLiveModeDelegatesToInjectedTransport(): void
    {
        $seen = [];
        $handler = new ProcHttpHandler(
            self::TOKEN,
            'live',
            null,
            static function (string $method, string $url, array $headers, string $body, int $timeoutMs) use (&$seen): PromiseInterface {
                $seen = compact('method', 'url', 'headers', 'body', 'timeoutMs');

                return resolve(['status' => 201, 'body' => 'created']);
            }
        );

        $payload = json_encode([
            'method' => 'post',
            'url' => 'http://127.0.0.1:9999/hook',
            'headers' => ['X-Test' => '1'],
            'body' => 'hello',
            'timeout_ms' => 2500,
        ], JSON_THROW_ON_ERROR);

        $promise = $handler(new ServerRequest(
            'POST',
            'http://127.0.0.1/request',
            ['X-Service-Token' => self::TOKEN, 'Content-Length' => (string) strlen($payload)],
            $payload,
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));

        self::assertInstanceOf(PromiseInterface::class, $promise);
        $resolved = null;
        $promise->then(static function ($resp) use (&$resolved): void {
            $resolved = $resp;
        });
        self::assertNotNull($resolved);
        self::assertSame(200, $resolved->getStatusCode());
        self::assertSame(['ok' => true, 'stubbed' => false, 'status' => 201, 'body' => 'created'], json_decode((string) $resolved->getBody(), true));
        self::assertSame('POST', $seen['method']);
        self::assertSame(2500, $seen['timeoutMs']);
        self::assertSame(['X-Test' => '1'], $seen['headers']);
    }

    public function testRejectsUnauthorizedNonLoopbackAndInvalidScheme(): void
    {
        $handler = new ProcHttpHandler(self::TOKEN, 'sink');

        $nonLoopback = $handler(new ServerRequest('GET', 'http://127.0.0.1/health', [], '', '1.1', ['REMOTE_ADDR' => '10.0.0.2']));
        self::assertSame(403, $nonLoopback->getStatusCode());

        $unauth = $handler(new ServerRequest('POST', 'http://127.0.0.1/request', [], '{}', '1.1', ['REMOTE_ADDR' => '127.0.0.1']));
        self::assertSame(401, $unauth->getStatusCode());

        $badUrl = json_encode(['method' => 'GET', 'url' => 'file:///etc/passwd'], JSON_THROW_ON_ERROR);
        $resp = $handler(new ServerRequest(
            'POST',
            'http://127.0.0.1/request',
            ['X-Service-Token' => self::TOKEN, 'Content-Length' => (string) strlen($badUrl)],
            $badUrl,
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(400, $resp->getStatusCode());
        self::assertSame('invalid_url', json_decode((string) $resp->getBody(), true)['error']);
    }

    private function removeTree(string $dir): void
    {
        if (!is_dir($dir)) {
            return;
        }
        $items = scandir($dir);
        if ($items === false) {
            return;
        }
        foreach ($items as $item) {
            if ($item === '.' || $item === '..') {
                continue;
            }
            $full = $dir . DIRECTORY_SEPARATOR . $item;
            if (is_dir($full) && !is_link($full)) {
                $this->removeTree($full);
            } else {
                @unlink($full);
            }
        }
        @rmdir($dir);
    }
}
