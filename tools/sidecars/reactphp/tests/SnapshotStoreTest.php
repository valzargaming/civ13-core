<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\DmVm\FullSnapshotAdapter;
use Civ13Core\Sidecars\GameServer\GameServer;
use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;
use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\EntityId;
use PHPUnit\Framework\TestCase;

final class SnapshotStoreTest extends TestCase
{
    private string $tempDir;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_snap_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
    }

    protected function tearDown(): void
    {
        $this->removeTree($this->tempDir);
    }

    public function testBaseSnapshotRoundTripAllSectionsAndDetectsCorruption(): void
    {
        $sections = [
            SnapshotCodec::TAG_WORLD_META => '{"round":1}',
            SnapshotCodec::TAG_ICONS_APP => 'icons',
            SnapshotCodec::TAG_TURF_PAGES => 'turfs',
            SnapshotCodec::TAG_ENTITIES => 'entities',
            SnapshotCodec::TAG_VM_HEAP => 'heap',
            SnapshotCodec::TAG_VM_FIBERS => 'fibers',
            SnapshotCodec::TAG_VM_TIMERS => 'timers',
            SnapshotCodec::TAG_VM_SIGNALS => 'signals',
            SnapshotCodec::TAG_VM_RNG => 'rng',
            SnapshotCodec::TAG_EFFECTS_IO => 'effects',
        ];

        $wire = SnapshotCodec::encodeBase(1234, 7, $sections, 3);
        $decoded = SnapshotCodec::decodeBase($wire);
        self::assertSame(1, $decoded['version']);
        self::assertSame(3, $decoded['flags']);
        self::assertSame(1234, $decoded['tick']);
        self::assertSame(7, $decoded['generation']);
        self::assertSame($sections, $decoded['sections']);

        $corrupted = $wire;
        $corrupted[40] = chr(ord($corrupted[40]) ^ 0xFF);
        $this->expectException(InvalidRequestException::class);
        SnapshotCodec::decodeBase($corrupted);
    }

    public function testWalAppendIgnoresTruncatedEpochAndCompactsAtomically(): void
    {
        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'snap');
        $store->writeBase(100, 1, [
            SnapshotCodec::TAG_WORLD_META => '{"tick":100}',
            SnapshotCodec::TAG_VM_RNG => 'rng-v1',
        ]);

        $store->appendEpoch(1, 120, 10, [
            ['tag' => SnapshotCodec::TAG_WORLD_META, 'page_id' => 0, 'payload' => '{"tick":120}'],
        ], 'rnghash1');

        // Simulate a crash mid-write on epoch 2 (no commit marker).
        $partial = SnapshotCodec::encodeWalPage(2, 140, SnapshotCodec::TAG_VM_RNG, 0, 'rng-uncommitted');
        file_put_contents($store->walPath(), substr($partial, 0, strlen($partial) - 5), FILE_APPEND | LOCK_EX);

        $replayed = $store->replayWal();
        self::assertCount(1, $replayed);
        self::assertSame(1, $replayed[0]['epoch']);
        self::assertSame(120, $replayed[0]['tick']);
        self::assertSame(10, $replayed[0]['ledger_seq']);

        $compacted = $store->compact(2);
        self::assertSame(120, $compacted['tick']);
        self::assertSame(2, $compacted['generation']);
        self::assertSame('{"tick":120}', $compacted['sections'][SnapshotCodec::TAG_WORLD_META]);
        self::assertSame('rng-v1', $compacted['sections'][SnapshotCodec::TAG_VM_RNG]);
        self::assertSame(0, filesize($store->walPath()));
    }

    public function testIncrementalDirtyPageWalReplayCompactionAndRestore(): void
    {
        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'inc_snap');
        $server = GameServer::createFresh($store, 64, 64, 2, 314);
        $appFloor = $server->appearances()->internAppearance($server->appearances()->internIcon('icons/floors.dmi'), 'floor');
        $appWall = $server->appearances()->internAppearance($server->appearances()->internIcon('icons/walls.dmi'), 'wall');
        $appMob = $server->appearances()->internAppearance($server->appearances()->internIcon('icons/mob.dmi'), 'crew');

        // Fill multiple chunks on two z-levels.
        for ($y = 1; $y <= 48; $y++) {
            for ($x = 1; $x <= 48; $x++) {
                $server->turfs()->setTurf($x, $y, 1, 1, $appFloor, 0, 1);
            }
        }
        $server->turfs()->setTurf(5, 5, 2, 1, $appFloor, 2, 1);

        // Spawn > PAGE_SIZE entities so both page 0 and page 1 exist.
        $first = $server->world()->spawnEntity(1, 2, 2, 1, $appMob, 0, ['hp' => 100]);
        $last = $first;
        for ($i = 1; $i < EntityArena::PAGE_SIZE + 5; $i++) {
            $last = $server->world()->spawnEntity(1, ($i % 48) + 1, (intdiv($i, 48) % 48) + 1, 1, $appMob, 0, ['idx' => $i]);
        }
        $server->stepOnce();
        $server->writeBaseSnapshot();
        $fullBaseSize = filesize($store->basePath());

        // Epoch 2: mutate only 1 chunk on z=2 and 1 entity on page 1.
        $server->stepOnce();
        $server->turfs()->setTurf(5, 5, 2, 9, $appWall, 3, $server->epoch());
        $server->world()->setVar($last, 'idx', 99999);
        $server->world()->moveEntity($last, 33, 33, 1);
        $server->checkpoint(1);

        // Epoch 3: destroy $first on page 0 and mutate a turf on z=1.
        $server->stepOnce();
        $server->world()->destroyEntity($first);
        $server->turfs()->setTurf(20, 20, 1, 7, $appWall, 5, $server->epoch());
        $server->checkpoint(2);

        // Epoch 4: spawn a new entity reusing $first's recycled slot (gen 2) at an unoccupied tile.
        $server->stepOnce();
        $reused = $server->world()->spawnEntity(2, 49, 49, 1, $appMob, 0, ['reborn' => true]);
        $server->checkpoint(3);

        $walBytes = filesize($store->walPath());
        self::assertLessThan($fullBaseSize, $walBytes, 'Incremental WAL across 3 small epochs must be smaller than a single full base snapshot.');

        $adapter = new FullSnapshotAdapter();
        $fromWal = $adapter->restore($store);
        self::assertSame(['type_id' => 9, 'appearance_id' => $appWall, 'flags' => 3], $fromWal['turfs']->getTurf(5, 5, 2));
        self::assertSame(['type_id' => 7, 'appearance_id' => $appWall, 'flags' => 5], $fromWal['turfs']->getTurf(20, 20, 1));
        self::assertSame(['type_id' => 1, 'appearance_id' => $appFloor, 'flags' => 0], $fromWal['turfs']->getTurf(1, 1, 1));
        self::assertNull($fromWal['entities']->get($first));
        self::assertSame(99999, $fromWal['entities']->getVar($last, 'idx'));
        self::assertSame([33, 33, 1], $fromWal['entities']->getCoords($last));
        self::assertTrue($fromWal['entities']->getVar($reused, 'reborn'));
        self::assertSame([$reused], $fromWal['entities']->queryView(49, 49, 1, 0));

        // Compact atomically and verify restored state matches base+WAL identically.
        $compacted = $server->compactSnapshot();
        self::assertSame(0, filesize($store->walPath()));
        self::assertSame(2, $compacted['generation']);

        $fromCompacted = $adapter->restore($store);
        self::assertSame(['type_id' => 9, 'appearance_id' => $appWall, 'flags' => 3], $fromCompacted['turfs']->getTurf(5, 5, 2));
        self::assertSame(['type_id' => 7, 'appearance_id' => $appWall, 'flags' => 5], $fromCompacted['turfs']->getTurf(20, 20, 1));
        self::assertNull($fromCompacted['entities']->get($first));
        self::assertSame(99999, $fromCompacted['entities']->getVar($last, 'idx'));
        self::assertSame([33, 33, 1], $fromCompacted['entities']->getCoords($last));
        self::assertTrue($fromCompacted['entities']->getVar($reused, 'reborn'));
        // Next spawn after restore must pop the same free slot deterministically.
        self::assertSame(
            $server->world()->spawnEntity(3, 1, 1, 1),
            $fromCompacted['world']->spawnEntity(3, 1, 1, 1)
        );
    }

    public function testFullPagePatchPreservesDestroyedEntityGenerationWhenSinceEpochIsZero(): void
    {
        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'gen_zero_snap');
        $server = GameServer::createFresh($store, 16, 16, 1, 42);
        $e1 = $server->world()->spawnEntity(1, 2, 2, 1, 0, 0, ['tag' => 'first']);
        // Write base snapshot at epoch 0 so the next checkpoint runs with $since === 0 (mode = 'full').
        $server->writeBaseSnapshot();

        $server->stepOnce(); // epoch = 1
        self::assertTrue($server->world()->destroyEntity($e1));
        $server->checkpoint(1);

        $adapter = new FullSnapshotAdapter();
        $fromWal = $adapter->restore($store);
        self::assertNull($fromWal['entities']->get($e1));
        $e2Wal = $fromWal['world']->spawnEntity(2, 3, 3, 1, 0, 0, ['tag' => 'second']);
        self::assertNotSame($e1, $e2Wal);
        self::assertSame(EntityId::index($e1), EntityId::index($e2Wal));
        self::assertSame(2, EntityId::gen($e2Wal));

        $server->compactSnapshot();
        $fromCompacted = $adapter->restore($store);
        self::assertNull($fromCompacted['entities']->get($e1));
        $e2Comp = $fromCompacted['world']->spawnEntity(2, 3, 3, 1, 0, 0, ['tag' => 'second']);
        self::assertNotSame($e1, $e2Comp);
        self::assertSame(EntityId::index($e1), EntityId::index($e2Comp));
        self::assertSame(2, EntityId::gen($e2Comp));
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
