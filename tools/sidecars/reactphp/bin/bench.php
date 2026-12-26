<?php

declare(strict_types=1);

require __DIR__ . '/../vendor/autoload.php';

use Civ13Core\Sidecars\DmVm\ArenaWorldAccess;
use Civ13Core\Sidecars\DmVm\DeterministicRng;
use Civ13Core\Sidecars\DmVm\DmVm;
use Civ13Core\Sidecars\DmVm\RecordingHostEffects;
use Civ13Core\Sidecars\GameServer\GameServer;
use Civ13Core\Sidecars\NetProto\ActivityFrameBuilder;
use Civ13Core\Sidecars\ProcRustgFrameCodec;
use Civ13Core\Sidecars\ProcRustgWorker;
use Civ13Core\Sidecars\SnapshotCodec;
use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\WorldState\AppearanceTable;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\TurfGrid;

function bench(string $name, int $ops, callable $fn): void
{
    gc_collect_cycles();
    $memBefore = memory_get_usage(false);
    $startNs = hrtime(true);
    $extra = $fn();
    $elapsedSec = max(1e-9, (hrtime(true) - $startNs) / 1_000_000_000.0);
    $memAfter = memory_get_usage(false);
    $peakReal = memory_get_peak_usage(true);
    $opsPerSec = $ops / $elapsedSec;
    $extraStr = is_string($extra) && $extra !== '' ? " | {$extra}" : '';
    printf(
        "%-34s %8.2f ms | %12.0f ops/s | delta %6.2f MB | peak %6.2f MB%s\n",
        $name,
        $elapsedSec * 1000.0,
        $opsPerSec,
        ($memAfter - $memBefore) / 1_048_576.0,
        $peakReal / 1_048_576.0,
        $extraStr
    );
}

function removeTree(string $dir): void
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
            removeTree($full);
        } else {
            @unlink($full);
        }
    }
    @rmdir($dir);
}

echo "ReactPHP sidecar benchmark (PHP " . PHP_VERSION . ")\n";
echo str_repeat('-', 104) . "\n";

// 1. DeterministicRng
$rngOps = 100_000;
bench('DeterministicRng nextUint32', $rngOps, static function () use ($rngOps): string {
    $rng = new DeterministicRng(1234567, 0);
    $acc = 0;
    for ($i = 0; $i < $rngOps; $i++) {
        $acc ^= $rng->nextUint32();
    }

    return sprintf('acc=0x%08x', $acc & 0xFFFFFFFF);
});

// 2. TurfGrid writes & reads
$turfOps = 25_000;
bench('TurfGrid setTurf', $turfOps, static function () use ($turfOps): string {
    $grid = new TurfGrid(128, 128, 2);
    for ($i = 0; $i < $turfOps; $i++) {
        $x = ($i % 128) + 1;
        $y = (intdiv($i, 128) % 128) + 1;
        $z = ($i & 1) + 1;
        $grid->setTurf($x, $y, $z, ($i % 16) + 1, ($i % 64) + 1, $i & 7, 1 + intdiv($i, 5000));
    }
    $enc = $grid->encode();

    return 'encoded=' . strlen($enc) . 'B';
});

// 3. EntityArena spawn, same-chunk move, cross-chunk move, getVar, queryView
$spawnOps = 8_000;
$arena = new EntityArena();
$ids = [];
bench('EntityArena spawn', $spawnOps, static function () use ($arena, &$ids, $spawnOps): string {
    for ($i = 0; $i < $spawnOps; $i++) {
        $x = ($i % 128) + 1;
        $y = (intdiv($i, 128) % 128) + 1;
        $ids[] = $arena->spawn(10, $x, $y, 1, ($i % 32) + 1, 0, ['hp' => 100, 'tag' => 'e'], 1);
    }

    return 'count=' . count($ids);
});

$sameMoveOps = 20_000;
bench('EntityArena move (same-chunk)', $sameMoveOps, static function () use ($arena, $ids, $sameMoveOps): string {
    $n = count($ids);
    for ($i = 0; $i < $sameMoveOps; $i++) {
        $idx = $i % $n;
        $bx = intdiv($idx % 128, 16) * 16 + 1;
        $by = intdiv(intdiv($idx, 128) % 128, 16) * 16 + 1;
        $arena->move($ids[$idx], $bx + ($i & 15), $by + (($i >> 4) & 15), 1, 0, 2);
    }

    return '';
});

$crossMoveOps = 10_000;
bench('EntityArena move (cross-chunk)', $crossMoveOps, static function () use ($arena, $ids, $crossMoveOps): string {
    $n = count($ids);
    for ($i = 0; $i < $crossMoveOps; $i++) {
        $idx = $i % $n;
        $x = (($i * 17) % 128) + 1;
        $y = (($i * 31) % 128) + 1;
        $arena->move($ids[$idx], $x, $y, 1, 0, 3);
    }

    return '';
});

$getVarOps = 30_000;
$world = new ArenaWorldAccess($arena, 4);
bench('ArenaWorldAccess getVar', $getVarOps, static function () use ($world, $ids, $getVarOps): string {
    $n = count($ids);
    $sum = 0;
    for ($i = 0; $i < $getVarOps; $i++) {
        $sum += (int) $world->getVar($ids[$i % $n], 'hp');
    }

    return "sum={$sum}";
});

$queryOps = 500;
bench('EntityArena queryView (r=7)', $queryOps, static function () use ($arena, $queryOps): string {
    $total = 0;
    for ($i = 0; $i < $queryOps; $i++) {
        $cx = (($i * 7) % 100) + 10;
        $cy = (($i * 11) % 100) + 10;
        $total += count($arena->queryView($cx, $cy, 1, 7));
    }

    return "hits={$total}";
});

// 4. AppearanceTable internAppearance
$appOps = 20_000;
bench('AppearanceTable internAppearance', $appOps, static function () use ($appOps): string {
    $table = new AppearanceTable();
    $icon = $table->internIcon('icons/turf.dmi');
    $last = 0;
    for ($i = 0; $i < $appOps; $i++) {
        $last = $table->internAppearance($icon, 'state_' . ($i % 500), ($i % 4) * 2 + 1, 2.0, 0, null, 255);
    }

    return "unique={$last}";
});

// 5. ActivityFrameBuilder delta frames
$frameOps = 250;
bench('ActivityFrameBuilder delta frame', $frameOps, static function () use ($frameOps): string {
    $apps = new AppearanceTable();
    $floorApp = $apps->internAppearance($apps->internIcon('icons/floors.dmi'), 'floor');
    $mobApp = $apps->internAppearance($apps->internIcon('icons/mob.dmi'), 'mob');
    $turfs = new TurfGrid(64, 64, 1);
    for ($y = 1; $y <= 64; $y++) {
        for ($x = 1; $x <= 64; $x++) {
            $turfs->setTurf($x, $y, 1, 1, $floorApp, 0, 1);
        }
    }
    $entities = new EntityArena();
    $mobs = [];
    for ($i = 0; $i < 200; $i++) {
        $mobs[] = $entities->spawn(10, ($i % 32) + 1, (intdiv($i, 32) % 32) + 1, 1, $mobApp, 0, ['hp' => 100], 1);
    }
    $builder = new ActivityFrameBuilder();
    $builder->buildFrame($turfs, $entities, $apps, 16, 16, 1, 10, 1, true);
    $totalCells = 0;
    for ($f = 2; $f <= $frameOps + 1; $f++) {
        $entities->move($mobs[$f % 200], 16 + ($f % 5), 16 + (($f >> 2) % 5), 1, 0, $f);
        $frame = $builder->buildFrame($turfs, $entities, $apps, 16, 16, 1, 10, $f);
        $totalCells += count($frame['cells']);
    }

    return "cells={$totalCells}";
});

// 6. DmVm instruction loop + sleeping fiber scheduling
$vmIter = 30_000;
bench('DmVm tight loop (3 ops/iter)', $vmIter * 3, static function () use ($vmIter): string {
    $arena = new EntityArena();
    $world = new ArenaWorldAccess($arena);
    $effects = new RecordingHostEffects();
    $vm = new DmVm($world, $effects, new DeterministicRng(7));
    $ent = $world->spawnEntity(1, 1, 1, 1, 0, 0, ['count' => 0]);
    $vm->registerProc(1, [
        ['op' => 'set_local', 'dst' => 'i', 'value' => 0],
        ['op' => 'add_local', 'dst' => 'i', 'value' => 1],
        ['op' => 'jmp_if_lt', 'left' => ['local' => 'i'], 'right' => $vmIter, 'pc' => 1],
        ['op' => 'set_var', 'target' => 'self', 'name' => 'count', 'value' => ['local' => 'i']],
        ['op' => 'ret', 'value' => null],
    ]);
    $vm->spawnFiber(1, $ent);
    $exec = $vm->stepTick(1, $vmIter * 4);

    return "exec={$exec},count=" . $world->getVar($ent, 'count');
});

$fiberCount = 200;
$fiberTicks = 50;
bench('DmVm sleep/wake (200 fibers)', $fiberCount * $fiberTicks, static function () use ($fiberCount, $fiberTicks): string {
    $arena = new EntityArena();
    $world = new ArenaWorldAccess($arena);
    $effects = new RecordingHostEffects();
    $vm = new DmVm($world, $effects, new DeterministicRng(11));
    $vm->registerProc(2, [
        ['op' => 'set_local', 'dst' => 'i', 'value' => 0],
        ['op' => 'sleep', 'ticks' => 1],
        ['op' => 'add_local', 'dst' => 'i', 'value' => 1],
        ['op' => 'jmp_if_lt', 'left' => ['local' => 'i'], 'right' => $fiberTicks, 'pc' => 1],
        ['op' => 'ret', 'value' => null],
    ]);
    for ($i = 0; $i < $fiberCount; $i++) {
        $vm->spawnFiber(2, 0);
    }
    $totalExec = 0;
    for ($t = 1; $t <= $fiberTicks + 5; $t++) {
        $totalExec += $vm->stepTick($t, 100_000);
    }

    return "exec={$totalExec}";
});

// 7. SnapshotCodec & GameServer incremental checkpointing
$snapOps = 200;
$payload = random_bytes(65_536);
bench('SnapshotCodec encode/decode 64K', $snapOps, static function () use ($snapOps, $payload): string {
    $bytes = 0;
    for ($i = 0; $i < $snapOps; $i++) {
        $wire = SnapshotCodec::encodeBase($i, 1, [SnapshotCodec::TAG_TURF_PAGES => $payload]);
        $dec = SnapshotCodec::decodeBase($wire);
        $bytes = strlen($dec['sections'][SnapshotCodec::TAG_TURF_PAGES]);
    }

    return "sec={$bytes}B";
});

$tmpDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_bench_' . bin2hex(random_bytes(8));
mkdir($tmpDir, 0700, true);
try {
    $ckptOps = 20;
    bench('GameServer checkpoint (20 ep)', $ckptOps, static function () use ($tmpDir, $ckptOps): string {
        $store = new SnapshotStore($tmpDir . DIRECTORY_SEPARATOR . 'ckpt');
        $server = GameServer::createFresh($store, 64, 64, 1, 9);
        $appFloor = $server->appearances()->internAppearance($server->appearances()->internIcon('icons/floors.dmi'), 'floor');
        $appMob = $server->appearances()->internAppearance($server->appearances()->internIcon('icons/mob.dmi'), 'mob');
        for ($y = 1; $y <= 64; $y++) {
            for ($x = 1; $x <= 64; $x++) {
                $server->turfs()->setTurf($x, $y, 1, 1, $appFloor, 0, 1);
            }
        }
        $entIds = [];
        for ($i = 0; $i < 600; $i++) {
            $entIds[] = $server->world()->spawnEntity(1, ($i % 64) + 1, (intdiv($i, 64) % 64) + 1, 1, $appMob, 0, ['hp' => 100]);
        }
        $server->stepOnce();
        $server->writeBaseSnapshot();
        for ($i = 1; $i <= $ckptOps; $i++) {
            $server->turfs()->setTurf(($i % 16) + 1, 1, 1, 2, $appFloor, 1, $server->epoch() + 1);
            $server->enqueueAction('set_var', ['id' => $entIds[$i % 600], 'name' => 'hp', 'value' => 100 - $i]);
            $server->stepOnce();
            $server->checkpoint($i);
        }
        $walSize = is_file($store->walPath()) ? filesize($store->walPath()) : 0;
        $server->compactSnapshot();

        return sprintf('wal=%dB', (int) $walSize);
    });
} finally {
    removeTree($tmpDir);
}

// 8. ProcRustgWorker 64x64 noise grid
$gridW = 64;
$gridH = 64;
$noiseCells = $gridW * $gridH;
bench('ProcRustg noise 64x64', $noiseCells, static function () use ($gridW, $gridH): string {
    $worker = new ProcRustgWorker();
    if (defined(ProcRustgFrameCodec::class . '::OP_NOISE_2D_BATCH')) {
        $payload = json_encode(['seed' => 1337, 'x' => 0.0, 'y' => 0.0, 'width' => $gridW, 'height' => $gridH, 'scale' => 0.1], JSON_THROW_ON_ERROR);
        $res = $worker->handle(constant(ProcRustgFrameCodec::class . '::OP_NOISE_2D_BATCH'), 1, $payload);

        return 'mode=batch,bytes=' . strlen($res['payload']);
    }
    $bytes = 0;
    for ($y = 0; $y < $gridH; $y++) {
        for ($x = 0; $x < $gridW; $x++) {
            $payload = json_encode(['seed' => 1337, 'x' => $x, 'y' => $y, 'scale' => 0.1], JSON_THROW_ON_ERROR);
            $res = $worker->handle(ProcRustgFrameCodec::OP_NOISE_2D, $y * $gridW + $x, $payload);
            $bytes += strlen($res['payload']);
        }
    }

    return "mode=single,bytes={$bytes}";
});

printf("Peak real memory: %.2f MB\n", memory_get_peak_usage(true) / 1_048_576.0);
