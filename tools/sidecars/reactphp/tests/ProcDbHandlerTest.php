<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\ProcDbHandler;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SidecarConfigException;
use Civ13Core\Sidecars\SqliteObjectStore;
use PHPUnit\Framework\TestCase;
use React\Http\Message\ServerRequest;

final class ProcDbHandlerTest extends TestCase
{
    private const TOKEN = '0123456789abcdef0123456789abcdef';

    private string $tempDir;
    private SqliteObjectStore $store;
    private ProcDbHandler $handler;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_procdb_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
        $this->store = new SqliteObjectStore($this->tempDir . DIRECTORY_SEPARATOR . 'store.sqlite');
        $this->handler = new ProcDbHandler($this->store, self::TOKEN, 1024);
    }

    protected function tearDown(): void
    {
        $this->store->close();
        $this->removeTree($this->tempDir);
    }

    public function testHealthEndpointIsLoopbackOnlyAndReturnsOk(): void
    {
        $ok = ($this->handler)(new ServerRequest('GET', 'http://127.0.0.1/health', [], '', '1.1', ['REMOTE_ADDR' => '127.0.0.1']));
        self::assertSame(200, $ok->getStatusCode());
        self::assertSame(['ok' => true, 'service' => 'core_proc_db'], json_decode((string) $ok->getBody(), true));

        $wrongMethod = ($this->handler)(new ServerRequest('POST', 'http://127.0.0.1/health', [], '', '1.1', ['REMOTE_ADDR' => '127.0.0.1']));
        self::assertSame(405, $wrongMethod->getStatusCode());

        $nonLoopback = ($this->handler)(new ServerRequest('GET', 'http://127.0.0.1/health', [], '', '1.1', ['REMOTE_ADDR' => '192.168.1.50']));
        self::assertSame(403, $nonLoopback->getStatusCode());
    }

    public function testAuthAndKeyValidationFailClosed(): void
    {
        $noToken = ($this->handler)(new ServerRequest('GET', 'http://127.0.0.1/objects/a/b', [], '', '1.1', ['REMOTE_ADDR' => '127.0.0.1']));
        self::assertSame(401, $noToken->getStatusCode());

        $badToken = ($this->handler)(new ServerRequest('GET', 'http://127.0.0.1/objects/a/b', ['X-Storage-Token' => 'wrong'], '', '1.1', ['REMOTE_ADDR' => '127.0.0.1']));
        self::assertSame(401, $badToken->getStatusCode());

        $encodedTraversal = ($this->handler)(new ServerRequest(
            'GET',
            'http://127.0.0.1/objects/sector/%2e%2e/secret',
            ['X-Storage-Token' => self::TOKEN],
            '',
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(400, $encodedTraversal->getStatusCode());
        self::assertSame('invalid_key', json_decode((string) $encodedTraversal->getBody(), true)['error']);

        $withQuery = ($this->handler)(new ServerRequest(
            'GET',
            'http://127.0.0.1/objects/sector/a?x=1',
            ['X-Storage-Token' => self::TOKEN],
            '',
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(400, $withQuery->getStatusCode());
        self::assertFalse(Security::validateStoreKey('Uppercase'));
        self::assertFalse(Security::validateStoreKey('/leading'));
        self::assertFalse(Security::validateStoreKey('a\\b'));
        self::assertTrue(Security::validateStoreKey('sector/a1_chunk-01.json'));
    }

    public function testPutGetDeleteRoundTripAndBounds(): void
    {
        $payload = '{"hp":100,"name":"Beacon"}';
        $put = ($this->handler)(new ServerRequest(
            'PUT',
            'http://127.0.0.1/objects/sector/a1',
            ['X-Storage-Token' => self::TOKEN, 'Content-Length' => (string) strlen($payload)],
            $payload,
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(200, $put->getStatusCode());
        self::assertSame(['ok' => true, 'key' => 'sector/a1', 'bytes' => strlen($payload)], json_decode((string) $put->getBody(), true));

        $get = ($this->handler)(new ServerRequest(
            'GET',
            'http://127.0.0.1/objects/sector/a1',
            ['X-Storage-Token' => self::TOKEN],
            '',
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(200, $get->getStatusCode());
        self::assertSame(['ok' => true, 'key' => 'sector/a1', 'payload_json' => $payload], json_decode((string) $get->getBody(), true));

        $tooBig = ($this->handler)(new ServerRequest(
            'PUT',
            'http://127.0.0.1/objects/sector/big',
            ['X-Storage-Token' => self::TOKEN, 'Content-Length' => '2048'],
            '',
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(413, $tooBig->getStatusCode());

        $badJson = ($this->handler)(new ServerRequest(
            'PUT',
            'http://127.0.0.1/objects/sector/bad',
            ['X-Storage-Token' => self::TOKEN, 'Content-Length' => '3'],
            '{no',
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(400, $badJson->getStatusCode());
        self::assertSame('invalid_json', json_decode((string) $badJson->getBody(), true)['error']);

        $del = ($this->handler)(new ServerRequest(
            'DELETE',
            'http://127.0.0.1/objects/sector/a1',
            ['X-Storage-Token' => self::TOKEN],
            '',
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(200, $del->getStatusCode());
        self::assertSame(['ok' => true, 'deleted' => true], json_decode((string) $del->getBody(), true));

        $missing = ($this->handler)(new ServerRequest(
            'GET',
            'http://127.0.0.1/objects/sector/a1',
            ['X-Storage-Token' => self::TOKEN],
            '',
            '1.1',
            ['REMOTE_ADDR' => '127.0.0.1']
        ));
        self::assertSame(404, $missing->getStatusCode());
    }

    public function testOnlineBackupCreatesIsolatedClone(): void
    {
        $this->store->putObject('world/meta', '{"tick":42}');
        $backupPath = $this->tempDir . DIRECTORY_SEPARATOR . 'clone' . DIRECTORY_SEPARATOR . 'state.sqlite';
        $this->store->backupTo($backupPath);

        $clone = new SqliteObjectStore($backupPath);
        try {
            self::assertSame('{"tick":42}', $clone->getObject('world/meta'));
            $clone->putObject('world/meta', '{"tick":99}');
            self::assertSame('{"tick":42}', $this->store->getObject('world/meta'));
        } finally {
            $clone->close();
        }
    }

    public function testRejectsMemoryDbAndShortToken(): void
    {
        $this->expectException(SidecarConfigException::class);
        new SqliteObjectStore(':memory:');
    }

    public function testRejectsShortTokenFile(): void
    {
        $tokenPath = $this->tempDir . DIRECTORY_SEPARATOR . 'short.txt';
        file_put_contents($tokenPath, "too-short\n");
        $this->expectException(SidecarConfigException::class);
        Security::readTokenFile($tokenPath);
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
