<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\WorldState\AppearanceTable;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\EntityId;
use Civ13Core\Sidecars\WorldState\TurfGrid;
use Civ13Core\Sidecars\WorldState\WorldSnapshotAdapter;
use PHPUnit\Framework\TestCase;

final class WorldStateTest extends TestCase
{
    private string $tempDir;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_ws_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
    }

    protected function tearDown(): void
    {
        $this->removeTree($this->tempDir);
    }

    public function testEntityIdGenerationAndStaleHandleRejection(): void
    {
        $arena = new EntityArena();
        $first = $arena->spawn(10, 5, 5, 1, 1, 0, ['name' => 'crate'], 1);
        self::assertTrue(EntityId::isValid($first));
        self::assertSame(1, EntityId::index($first));
        self::assertSame(1, EntityId::gen($first));
        self::assertNotNull($arena->get($first));

        self::assertTrue($arena->destroy($first, 2));
        self::assertNull($arena->get($first));
        self::assertFalse($arena->move($first, 6, 6, 1, 0, 3));

        $reused = $arena->spawn(20, 8, 8, 1, 2, 0, ['name' => 'beacon'], 3);
        self::assertSame(1, EntityId::index($reused));
        self::assertSame(2, EntityId::gen($reused));
        self::assertNull($arena->get($first));
        self::assertSame('beacon', $arena->get($reused)['vars']['name']);
    }

    public function testArenaCreatesZeroReferenceCycles(): void
    {
        gc_collect_cycles();
        $arena = new EntityArena();
        $container = $arena->spawn(1, 2, 2, 1, 1, 0, ['tag' => 'locker'], 1);
        $ids = [];
        for ($i = 0; $i < 1000; $i++) {
            $id = $arena->spawn(2, ($i % 20) + 1, (intdiv($i, 20) % 20) + 1, 1, 1, $container, ['n' => $i], 1);
            $ids[] = $id;
        }
        for ($i = 0; $i < 500; $i++) {
            $arena->move($ids[$i], 10, 10, 1, 0, 2);
            $arena->destroy($ids[$i], 2);
        }
        unset($arena);
        self::assertSame(0, gc_collect_cycles());
    }

    public function testTurfGridPackedRoundTripAndDirtyChunks(): void
    {
        $grid = new TurfGrid(40, 40, 2);
        self::assertSame(['type_id' => 0, 'appearance_id' => 0, 'flags' => 0], $grid->getTurf(1, 1, 1));

        $grid->setTurf(5, 5, 1, 10, 3, 1, 1);
        $grid->setTurf(20, 20, 2, 11, 4, 2, 5);
        self::assertCount(2, $grid->dirtyChunksSince(0));
        self::assertCount(1, $grid->dirtyChunksSince(1));
        self::assertCount(0, $grid->dirtyChunksSince(5));

        $restored = TurfGrid::decode($grid->encode());
        self::assertSame(['type_id' => 10, 'appearance_id' => 3, 'flags' => 1], $restored->getTurf(5, 5, 1));
        self::assertSame(['type_id' => 11, 'appearance_id' => 4, 'flags' => 2], $restored->getTurf(20, 20, 2));
        self::assertSame(['type_id' => 0, 'appearance_id' => 0, 'flags' => 0], $restored->getTurf(1, 1, 1));
    }

    public function testWorldSnapshotAdapterBaseWalCompactRestoreRoundTrip(): void
    {
        $apps = new AppearanceTable();
        $iconFloor = $apps->internIcon('icons/floors.dmi');
        $appFloor = $apps->internAppearance($iconFloor, 'plating', 2, 2.0, 0);
        $appMob = $apps->internAppearance($apps->internIcon('icons/mob.dmi'), 'human', 4, 4.0, 1);

        $turfs = new TurfGrid(32, 32, 1);
        $turfs->setTurf(4, 4, 1, 1, $appFloor, 0, 1);

        $entities = new EntityArena();
        $mob = $entities->spawn(99, 4, 4, 1, $appMob, 0, ['hp' => 100], 1);

        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'world_snap');
        $adapter = new WorldSnapshotAdapter();
        $adapter->writeBase($store, 100, 1, ['round' => 1, 'stability' => 85], $turfs, $entities, $apps);

        // Mutate world and append epoch 1 to WAL.
        $turfs->setTurf(5, 4, 1, 2, $appFloor, 7, 2);
        $entities->move($mob, 5, 4, 1, 0, 2);
        $entities->setVar($mob, 'hp', 72, 2);
        $adapter->appendDirtyEpoch($store, 1, 140, 5, ['round' => 1, 'stability' => 60], $turfs, $entities, $apps, 1);

        $store->compact(2);
        $restored = $adapter->restore($store);

        self::assertSame(140, $restored['tick']);
        self::assertSame(2, $restored['generation']);
        self::assertSame(['round' => 1, 'stability' => 60], $restored['meta']);
        self::assertSame(['type_id' => 1, 'appearance_id' => $appFloor, 'flags' => 0], $restored['turfs']->getTurf(4, 4, 1));
        self::assertSame(['type_id' => 2, 'appearance_id' => $appFloor, 'flags' => 7], $restored['turfs']->getTurf(5, 4, 1));
        self::assertSame(72, $restored['entities']->get($mob)['vars']['hp']);
        self::assertSame(5, $restored['entities']->get($mob)['x']);
        self::assertSame([$mob], $restored['entities']->queryView(5, 4, 1, 2));
        self::assertSame(2, $restored['appearances']->iconCount());
        self::assertSame(2, $restored['appearances']->appearanceCount());
    }

    public function testSoAHelpersPruneDestroyedAndAppearanceKeyCollisionSafety(): void
    {
        $arena = new EntityArena();
        $e1 = $arena->spawn(5, 3, 4, 1, 42, 0, ['hp' => 80], 1);
        $e2 = $arena->spawn(5, 4, 4, 1, 43, 0, ['hp' => 90], 2);

        self::assertSame(80, $arena->getVar($e1, 'hp'));
        self::assertNull($arena->getVar($e1, 'missing'));
        self::assertSame([3, 4, 1], $arena->getCoords($e1));
        self::assertSame(42, $arena->getAppearanceId($e1));
        self::assertSame(1, $arena->getEpoch($e1));

        // Same-chunk move updates coordinates while remaining discoverable in spatial index.
        self::assertTrue($arena->move($e1, 15, 15, 1, 0, 3));
        self::assertSame([15, 15, 1], $arena->getCoords($e1));
        self::assertSame([$e1], $arena->queryView(15, 15, 1, 0));

        // Cross-chunk move leaves old bucket cleanly.
        self::assertTrue($arena->move($e1, 20, 20, 1, 0, 4));
        self::assertSame([], $arena->queryView(15, 15, 1, 0));
        self::assertSame([$e1], $arena->queryView(20, 20, 1, 0));

        $arena->destroy($e1, 5);
        $arena->destroy($e2, 9);
        self::assertSame([$e1, $e2], $arena->destroyedSince(0));
        self::assertSame(1, $arena->pruneDestroyedUpTo(5));
        self::assertSame([$e2], $arena->destroyedSince(0));

        $apps = new AppearanceTable();
        $icon = $apps->internIcon('icons/test.dmi');
        $a1 = $apps->internAppearance($icon, "a\0b", 2, 2.0, 0, "c", 255);
        $a2 = $apps->internAppearance($icon, "b", 2, 2.0, 0, "c\0a", 255);
        $a3 = $apps->internAppearance($icon, "a\0b", 2, 2.0, 0, "c", 255);
        self::assertNotSame($a1, $a2);
        self::assertSame($a1, $a3);

        $grid = new TurfGrid(32, 32, 2);
        $keyInt = TurfGrid::chunkKeyInt(2, 1, 0);
        self::assertSame('2:1:0', TurfGrid::chunkKeyString($keyInt));
        self::assertSame($keyInt, TurfGrid::parseChunkKey('2:1:0'));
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
