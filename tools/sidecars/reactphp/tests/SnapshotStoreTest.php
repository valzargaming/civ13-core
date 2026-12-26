<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;
use Civ13Core\Sidecars\SnapshotStore;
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
