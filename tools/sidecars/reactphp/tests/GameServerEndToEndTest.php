<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\DmVm\DmVm;
use Civ13Core\Sidecars\GameServer\GameServer;
use Civ13Core\Sidecars\GameServer\PlaytestCloneHarness;
use Civ13Core\Sidecars\GameServer\TopicTcpServer;
use Civ13Core\Sidecars\NetProto\TopicCodec;
use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\SqliteObjectStore;
use PHPUnit\Framework\TestCase;
use React\EventLoop\Loop;
use React\Http\Message\ServerRequest;
use React\Socket\ConnectionInterface;
use React\Socket\Connector;
use Throwable;

final class GameServerEndToEndTest extends TestCase
{
    private const AGENT_TOKEN = '11111111111111112222222222222222';
    private const HTTP_TOKEN = '33333333333333334444444444444444';
    private const PROC_PENDING_HTTP = 10;

    private string $tempDir;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_gs_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
    }

    protected function tearDown(): void
    {
        $this->removeTree($this->tempDir);
    }

    public function testLoopbackTopicTcpStatusAuthWatchAndDeltaPlay(): void
    {
        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'tcp_snap');
        $server = GameServer::createFresh($store, 16, 16, 1, 77);
        $appFloor = $server->appearances()->internAppearance($server->appearances()->internIcon('icons/floors.dmi'), 'floor');
        $appMob = $server->appearances()->internAppearance($server->appearances()->internIcon('icons/mob.dmi'), 'crew');
        $server->turfs()->setTurf(5, 5, 1, 1, $appFloor, 0, 1);
        $mob = $server->world()->spawnEntity(10, 5, 5, 1, $appMob, 0, ['name' => 'Ada']);
        $server->stepOnce();

        $loop = Loop::get();
        $topic = new TopicTcpServer($server, self::AGENT_TOKEN, '127.0.0.1', 0, $loop);
        $address = $topic->address();
        $connector = new Connector($loop);

        $replies = [];
        $error = null;
        $timer = $loop->addTimer(5.0, static function () use ($loop, &$error): void {
            $error = new \RuntimeException('Topic TCP test timed out.');
            $loop->stop();
        });

        $sendQuery = static function (ConnectionInterface $conn, string $query) {
            return new \React\Promise\Promise(static function (callable $resolve) use ($conn, $query): void {
                $buf = '';
                $onData = static function (string $chunk) use ($conn, &$buf, &$onData, $resolve): void {
                    $buf .= $chunk;
                    if (strlen($buf) >= 4) {
                        /** @var array{len: int} $hdr */
                        $hdr = unpack('nlen', substr($buf, 2, 2));
                        if (strlen($buf) >= 4 + $hdr['len']) {
                            $conn->removeListener('data', $onData);
                            $resolve(TopicCodec::decodeReply(substr($buf, 0, 4 + $hdr['len'])));
                        }
                    }
                };
                $conn->on('data', $onData);
                $conn->write(TopicCodec::encodeRequest($query));
            });
        };

        $connector->connect($address)
            ->then(static function (ConnectionInterface $conn) use (&$replies, $sendQuery, $server, $mob, $loop, $timer) {
                return $sendQuery($conn, 'status')
                    ->then(static function (array $r) use (&$replies, $sendQuery, $conn) {
                        $replies['status'] = json_decode((string) $r['value'], true);

                        return $sendQuery($conn, 'agent_control=1&action=status&token=wrong');
                    })
                    ->then(static function (array $r) use (&$replies, $sendQuery, $conn) {
                        $replies['unauth'] = json_decode((string) $r['value'], true);
                        $watchArgs = json_encode(['viewer' => 'v1', 'cx' => 5, 'cy' => 5, 'z' => 1, 'radius' => 2], JSON_THROW_ON_ERROR);

                        return $sendQuery($conn, 'agent_control=1&action=watch&token=' . self::AGENT_TOKEN . '&args=' . urlencode($watchArgs));
                    })
                    ->then(static function (array $r) use (&$replies, $sendQuery, $conn, $mob) {
                        $replies['watch'] = json_decode((string) $r['value'], true);
                        $playArgs = json_encode(['do' => 'move', 'id' => $mob, 'x' => 6, 'y' => 5, 'z' => 1], JSON_THROW_ON_ERROR);

                        return $sendQuery($conn, 'agent_control=1&action=play&token=' . self::AGENT_TOKEN . '&args=' . urlencode($playArgs));
                    })
                    ->then(static function (array $r) use (&$replies, $sendQuery, $conn, $server) {
                        $replies['play'] = json_decode((string) $r['value'], true);
                        $server->stepOnce();
                        $frameArgs = json_encode(['viewer' => 'v1'], JSON_THROW_ON_ERROR);

                        return $sendQuery($conn, 'agent_control=1&action=frame&token=' . self::AGENT_TOKEN . '&args=' . urlencode($frameArgs));
                    })
                    ->then(static function (array $r) use (&$replies, $conn, $loop, $timer): void {
                        $replies['frame'] = json_decode((string) $r['value'], true);
                        $conn->close();
                        $loop->cancelTimer($timer);
                        $loop->stop();
                    });
            })
            ->catch(static function (Throwable $e) use (&$error, $loop, $timer): void {
                $error = $e;
                $loop->cancelTimer($timer);
                $loop->stop();
            });

        $loop->run();
        $topic->close();

        if ($error !== null) {
            throw $error;
        }

        self::assertSame('civ13-core-world', $replies['status']['game_id']);
        self::assertSame('reactphp', $replies['status']['runtime']);
        self::assertSame(['ok' => false, 'error' => 'unauthorized'], $replies['unauth']);
        self::assertTrue($replies['watch']['ok']);
        self::assertSame(1, $replies['watch']['frame']['reset']);
        self::assertSame(['ok' => true, 'queued' => true], $replies['play']);
        self::assertSame(0, $replies['frame']['frame']['reset']);
        self::assertSame(1, $replies['frame']['frame']['delta']);
        self::assertSame([[6, 5, 1, $appMob, $mob]], $replies['frame']['frame']['cells']);
    }

    public function testPlaytestCloneIsolatesWorldSqliteAndHttpSink(): void
    {
        $registerProcs = static function (DmVm $vm): void {
            $vm->registerProc(self::PROC_PENDING_HTTP, [
                ['op' => 'submit_effect', 'dst' => 'res', 'kind' => 'http', 'payload' => ['url' => 'https://example.invalid/alert']],
                ['op' => 'set_var', 'target' => 'self', 'name' => 'http_err', 'value' => ['local_key' => 'res', 'key' => 'error']],
                ['op' => 'ret', 'value' => null],
            ]);
        };

        $prodStore = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'prod_snap');
        $prodDb = new SqliteObjectStore($this->tempDir . DIRECTORY_SEPARATOR . 'prod.sqlite');
        $prodDb->putObject('sector/1', '{"owner":"prod"}');

        $prod = GameServer::createFresh($prodStore, 16, 16, 1, 55);
        $registerProcs($prod->vm());
        $mob = $prod->world()->spawnEntity(10, 4, 4, 1, 0, 0, ['hp' => 100]);
        $prod->vm()->spawnFiber(self::PROC_PENDING_HTTP, $mob);
        $prod->stepOnce(); // Submits pending HTTP effect and suspends fiber.

        $clone = PlaytestCloneHarness::cloneFrom(
            $prod,
            $prodDb,
            $this->tempDir . DIRECTORY_SEPARATOR . 'clone',
            self::HTTP_TOKEN,
            $registerProcs
        );
        try {
            self::assertSame(1, $clone['stubbed_effects']);
            $clone['server']->stepOnce(); // Resumes stubbed fiber in clone only.
            $clone['server']->world()->setVar($mob, 'hp', 12);
            $clone['db']->putObject('sector/1', '{"owner":"clone"}');

            $hookBody = json_encode(['method' => 'POST', 'url' => 'https://example.invalid/discord', 'body' => '{"test":1}'], JSON_THROW_ON_ERROR);
            $hookResp = ($clone['http_handler'])(new ServerRequest(
                'POST',
                'http://127.0.0.1/request',
                ['X-Service-Token' => self::HTTP_TOKEN, 'Content-Length' => (string) strlen($hookBody)],
                $hookBody,
                '1.1',
                ['REMOTE_ADDR' => '127.0.0.1']
            ));
            self::assertSame(200, $hookResp->getStatusCode());
            self::assertTrue(json_decode((string) $hookResp->getBody(), true)['stubbed']);
            self::assertFileExists($clone['outbox_path']);

            // Clone saw deterministic stubbed HTTP error and mutated state.
            self::assertSame('playtest_stubbed', $clone['server']->world()->getVar($mob, 'http_err'));
            self::assertSame(12, $clone['server']->world()->getVar($mob, 'hp'));
            self::assertSame('{"owner":"clone"}', $clone['db']->getObject('sector/1'));

            // Production world, pending fiber, and SQLite DB remain untouched.
            self::assertSame(100, $prod->world()->getVar($mob, 'hp'));
            self::assertNull($prod->world()->getVar($mob, 'http_err'));
            self::assertCount(1, $prod->vm()->activeFibers());
            self::assertSame('{"owner":"prod"}', $prodDb->getObject('sector/1'));
        } finally {
            $clone['db']->close();
            $prodDb->close();
        }
    }

    public function testCheckpointCompactAndZeroGcCycles(): void
    {
        gc_collect_cycles();
        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'ckpt_snap');
        $server = GameServer::createFresh($store, 16, 16, 1, 13);
        $mob = $server->world()->spawnEntity(1, 2, 2, 1, 0, 0, ['x' => 0]);
        $server->writeBaseSnapshot();

        for ($i = 0; $i < 50; $i++) {
            $server->enqueueAction('set_var', ['id' => $mob, 'name' => 'x', 'value' => $i]);
            $server->stepOnce();
            if ($i === 24) {
                $server->checkpoint(25);
            }
        }
        $server->checkpoint(50);
        $compacted = $server->compactSnapshot();

        self::assertSame(50, $compacted['tick']);
        self::assertSame(2, $compacted['generation']);
        self::assertSame(0, filesize($store->walPath()));

        unset($server, $store);
        self::assertSame(0, gc_collect_cycles());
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
