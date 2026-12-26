<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\DmVm\ArenaWorldAccess;
use Civ13Core\Sidecars\DmVm\DeterministicRng;
use Civ13Core\Sidecars\DmVm\DmVm;
use Civ13Core\Sidecars\DmVm\FullSnapshotAdapter;
use Civ13Core\Sidecars\DmVm\RecordingHostEffects;
use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\WorldState\AppearanceTable;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\TurfGrid;
use PHPUnit\Framework\TestCase;

final class DmVmTest extends TestCase
{
    private const PROC_MAIN = 1;
    private const PROC_SUB_ROLL = 2;
    private const PROC_TIMER_BUMP = 3;
    private const PROC_SIG_ALERT = 4;
    private const PROC_LOOP = 5;

    private string $tempDir;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_dmvm_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
    }

    protected function tearDown(): void
    {
        $this->removeTree($this->tempDir);
    }

    public function testMidSleepFullWorldAndVmSnapshotMatchesUninterruptedRunBitForBit(): void
    {
        // Uninterrupted run (VM A): ticks 1..20 with effect completing at tick 10.
        $a = $this->createScenarioPair(4242);
        $a['vm']->spawnFiber(self::PROC_MAIN, $a['entity']);
        for ($tick = 1; $tick <= 20; $tick++) {
            $a['world']->epoch = $tick;
            if ($tick === 10) {
                $a['effects']->completeEffect(1, ['ok' => true, 'bonus' => 7]);
            }
            $a['vm']->stepTick($tick);
        }

        // Interrupted run (VM B): ticks 1..7 -> write 10-section C13SNAP -> restore fresh VM C -> ticks 8..20.
        $b = $this->createScenarioPair(4242);
        $b['vm']->spawnFiber(self::PROC_MAIN, $b['entity']);
        for ($tick = 1; $tick <= 7; $tick++) {
            $b['world']->epoch = $tick;
            $b['vm']->stepTick($tick);
        }

        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'full_snap');
        $adapter = new FullSnapshotAdapter();
        $adapter->writeBase($store, 7, 1, ['round' => 1, 'mode' => 'kscc13'], $b['turfs'], $b['arena'], $b['apps'], $b['vm']);

        $restored = $adapter->restore($store);
        $this->registerScenarioProcs($restored['vm']);
        self::assertSame(7, $restored['tick']);
        self::assertCount(1, $restored['vm']->activeFibers());

        for ($tick = 8; $tick <= 20; $tick++) {
            $restored['world']->epoch = $tick;
            if ($tick === 10) {
                $restored['effects']->completeEffect(1, ['ok' => true, 'bonus' => 7]);
            }
            $restored['vm']->stepTick($tick);
        }

        self::assertSame($a['arena']->get($a['entity'])['vars'], $restored['entities']->get($a['entity'])['vars']);
        self::assertSame($a['arena']->get($a['entity'])['x'], $restored['entities']->get($a['entity'])['x']);
        self::assertSame($a['arena']->get($a['entity'])['y'], $restored['entities']->get($a['entity'])['y']);
        self::assertSame($a['effects']->chatLog, $restored['effects']->chatLog);
        self::assertSame($a['vm']->rng()->stateHash(), $restored['vm']->rng()->stateHash());
        self::assertSame($a['vm']->rng()->nextUint32(), $restored['vm']->rng()->nextUint32());
    }

    public function testPlaytestCloneStubsPendingHttpEffectsDeterministically(): void
    {
        $pair = $this->createScenarioPair(99);
        $pair['vm']->spawnFiber(self::PROC_MAIN, $pair['entity']);
        for ($tick = 1; $tick <= 7; $tick++) {
            $pair['world']->epoch = $tick;
            $pair['vm']->stepTick($tick);
        }

        $store = new SnapshotStore($this->tempDir . DIRECTORY_SEPARATOR . 'clone_snap');
        $adapter = new FullSnapshotAdapter();
        $adapter->writeBase($store, 7, 1, ['round' => 1], $pair['turfs'], $pair['arena'], $pair['apps'], $pair['vm']);

        $clone = $adapter->cloneForPlaytest($store, 'http');
        $this->registerScenarioProcs($clone['vm']);
        self::assertSame(1, $clone['stubbed_effects']);
        for ($tick = 8; $tick <= 20; $tick++) {
            $clone['world']->epoch = $tick;
            $clone['vm']->stepTick($tick);
        }

        $vars = $clone['entities']->get($pair['entity'])['vars'];
        self::assertSame('playtest_stubbed', $vars['http_error']);
    }

    public function testInstructionBudgetPreemptionAndZeroReferenceCycles(): void
    {
        gc_collect_cycles();
        $arena = new EntityArena();
        $world = new ArenaWorldAccess($arena);
        $effects = new RecordingHostEffects();
        $vm = new DmVm($world, $effects, new DeterministicRng(7));
        $entity = $world->spawnEntity(1, 1, 1, 1, 0, 0, ['count' => 0]);

        $vm->registerProc(self::PROC_LOOP, [
            ['op' => 'set_local', 'dst' => 'i', 'value' => 0],
            ['op' => 'add_local', 'dst' => 'i', 'value' => 1],
            ['op' => 'jmp_if_lt', 'left' => ['local' => 'i'], 'right' => 10, 'pc' => 1],
            ['op' => 'set_var', 'target' => 'self', 'name' => 'count', 'value' => ['local' => 'i']],
            ['op' => 'ret', 'value' => null],
        ]);

        $vm->spawnFiber(self::PROC_LOOP, $entity);
        $executedTick1 = $vm->stepTick(1, 5);
        self::assertSame(5, $executedTick1);
        self::assertSame(0, $world->getVar($entity, 'count'));

        for ($tick = 2; $tick <= 10; $tick++) {
            $vm->stepTick($tick, 5);
        }
        self::assertSame(10, $world->getVar($entity, 'count'));
        self::assertSame([], $vm->activeFibers());

        unset($vm, $effects, $world, $arena);
        self::assertSame(0, gc_collect_cycles());
    }

    /**
     * @return array{turfs: TurfGrid, arena: EntityArena, apps: AppearanceTable, world: ArenaWorldAccess, effects: RecordingHostEffects, vm: DmVm, entity: int}
     */
    private function createScenarioPair(int $seed): array
    {
        $apps = new AppearanceTable();
        $appId = $apps->internAppearance($apps->internIcon('icons/mob.dmi'), 'crew');
        $turfs = new TurfGrid(16, 16, 1);
        $turfs->setTurf(3, 3, 1, 1, $appId, 0, 1);

        $arena = new EntityArena();
        $world = new ArenaWorldAccess($arena, 1);
        $effects = new RecordingHostEffects();
        $vm = new DmVm($world, $effects, new DeterministicRng($seed));
        $this->registerScenarioProcs($vm);
        $entity = $world->spawnEntity(10, 3, 3, 1, $appId, 0, ['stability' => 100]);

        return compact('turfs', 'arena', 'apps', 'world', 'effects', 'vm', 'entity');
    }

    private function registerScenarioProcs(DmVm $vm): void
    {
        $vm->registerProc(self::PROC_SUB_ROLL, [
            ['op' => 'rand_local', 'dst' => 'r', 'min' => 1, 'max' => 20],
            ['op' => 'ret', 'value' => ['local' => 'r']],
        ]);

        $vm->registerProc(self::PROC_TIMER_BUMP, [
            ['op' => 'get_var', 'dst' => 'cur', 'target' => 'self', 'name' => 'stability'],
            ['op' => 'add_local', 'dst' => 'cur', 'value' => ['arg' => 0]],
            ['op' => 'set_var', 'target' => 'self', 'name' => 'stability', 'value' => ['local' => 'cur']],
            ['op' => 'emit_chat', 'target' => 'self', 'message' => 'timer_fired'],
            ['op' => 'ret', 'value' => null],
        ]);

        $vm->registerProc(self::PROC_SIG_ALERT, [
            ['op' => 'set_var', 'target' => 'self', 'name' => 'alerted', 'value' => true],
            ['op' => 'emit_chat', 'target' => 'self', 'message' => 'signal_received'],
            ['op' => 'ret', 'value' => null],
        ]);

        $vm->registerProc(self::PROC_MAIN, [
            ['op' => 'register_signal', 'target' => 'self', 'signal' => 'breach', 'proc_id' => self::PROC_SIG_ALERT],
            ['op' => 'call', 'dst' => 'roll', 'target' => 'self', 'proc_id' => self::PROC_SUB_ROLL],
            ['op' => 'set_var', 'target' => 'self', 'name' => 'initial_roll', 'value' => ['local' => 'roll']],
            ['op' => 'add_timer', 'target' => 'self', 'proc_id' => self::PROC_TIMER_BUMP, 'ticks' => 12, 'args' => [-15]],
            ['op' => 'sleep', 'ticks' => 4],
            ['op' => 'move_entity', 'target' => 'self', 'x' => 7, 'y' => 5, 'z' => 1],
            ['op' => 'send_signal', 'target' => 'self', 'signal' => 'breach'],
            ['op' => 'submit_effect', 'dst' => 'http_res', 'kind' => 'http', 'payload' => ['url' => 'https://example.invalid/ping']],
            ['op' => 'set_var', 'target' => 'self', 'name' => 'http_bonus', 'value' => ['local_key' => 'http_res', 'key' => 'bonus']],
            ['op' => 'set_var', 'target' => 'self', 'name' => 'http_error', 'value' => ['local_key' => 'http_res', 'key' => 'error']],
            ['op' => 'emit_chat', 'target' => 'self', 'message' => 'done'],
            ['op' => 'ret', 'value' => null],
        ]);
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
