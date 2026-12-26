<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\ProcDbHandler;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SqliteObjectStore;
use PHPUnit\Framework\TestCase;
use React\EventLoop\Loop;
use React\Http\Browser;
use React\Http\HttpServer;
use React\Http\Middleware\RequestBodyBufferMiddleware;
use React\Socket\SocketServer;
use Throwable;

final class LoopbackServerSmokeTest extends TestCase
{
    private const TOKEN = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

    private string $tempDir;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_loopback_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
    }

    protected function tearDown(): void
    {
        $this->removeTree($this->tempDir);
    }

    public function testProcDbServesHealthAndObjectLifecycleOverLoopbackTcp(): void
    {
        $store = new SqliteObjectStore($this->tempDir . DIRECTORY_SEPARATOR . 'smoke.sqlite');
        $handler = new ProcDbHandler($store, self::TOKEN, Security::DEFAULT_MAX_PAYLOAD_BYTES);

        $loop = Loop::get();
        $socket = new SocketServer('127.0.0.1:0', [], $loop);
        $server = new HttpServer($loop, new RequestBodyBufferMiddleware(Security::DEFAULT_MAX_PAYLOAD_BYTES), $handler);
        $server->listen($socket);

        $baseUrl = str_replace('tcp://', 'http://', (string) $socket->getAddress());
        $browser = (new Browser($loop))->withRejectErrorResponse(false);
        $error = null;
        $results = [];

        $timer = $loop->addTimer(5.0, static function () use ($loop, &$error): void {
            $error = new \RuntimeException('Loopback smoke test timed out.');
            $loop->stop();
        });

        $payload = '{"sector":"a1","power":true}';
        $browser->get($baseUrl . '/health')
            ->then(static function ($res) use (&$results, $browser, $baseUrl, $payload) {
                $results['health'] = [$res->getStatusCode(), json_decode((string) $res->getBody(), true)];

                return $browser->put(
                    $baseUrl . '/objects/sector/a1',
                    ['X-Storage-Token' => self::TOKEN, 'Content-Length' => (string) strlen($payload)],
                    $payload
                );
            })
            ->then(static function ($res) use (&$results, $browser, $baseUrl) {
                $results['put'] = [$res->getStatusCode(), json_decode((string) $res->getBody(), true)];

                return $browser->get($baseUrl . '/objects/sector/a1', ['X-Storage-Token' => self::TOKEN]);
            })
            ->then(static function ($res) use (&$results, $browser, $baseUrl) {
                $results['get'] = [$res->getStatusCode(), json_decode((string) $res->getBody(), true)];

                return $browser->delete($baseUrl . '/objects/sector/a1', ['X-Storage-Token' => self::TOKEN]);
            })
            ->then(static function ($res) use (&$results, $loop, $timer): void {
                $results['delete'] = [$res->getStatusCode(), json_decode((string) $res->getBody(), true)];
                $loop->cancelTimer($timer);
                $loop->stop();
            })
            ->catch(static function (Throwable $e) use (&$error, $loop, $timer): void {
                $error = $e;
                $loop->cancelTimer($timer);
                $loop->stop();
            });

        $loop->run();
        $socket->close();
        $store->close();

        if ($error !== null) {
            throw $error;
        }

        self::assertSame([200, ['ok' => true, 'service' => 'core_proc_db']], $results['health']);
        self::assertSame([200, ['ok' => true, 'key' => 'sector/a1', 'bytes' => strlen($payload)]], $results['put']);
        self::assertSame([200, ['ok' => true, 'key' => 'sector/a1', 'payload_json' => $payload]], $results['get']);
        self::assertSame([200, ['ok' => true, 'deleted' => true]], $results['delete']);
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
