<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;

/**
 * Deterministic serializable DM IR virtual machine using explicit CallFrame DTO stacks (no native PHP Fiber).
 */
final class DmVm
{
    /** @var array<int, list<array<string, mixed>>> */
    private array $procs = [];

    /** @var array<int, FiberRecord> */
    private array $fibers = [];
    private int $nextFiberId = 1;
    private int $nextSleepSeq = 1;
    private int $currentTick = 0;

    /** @var array<int, mixed> Non-spatial VM heap values (lists/closures/datums) */
    private array $heap = [];
    private int $nextHeapId = 1;

    private TimerQueue $timers;
    private SignalTable $signals;
    private DeterministicRng $rng;

    public function __construct(
        private WorldAccessInterface $world,
        private HostEffectsInterface $effects,
        ?DeterministicRng $rng = null,
    ) {
        $this->timers = new TimerQueue();
        $this->signals = new SignalTable();
        $this->rng = $rng ?? new DeterministicRng(1, 0);
    }

    /**
     * @param list<array<string, mixed>> $instructions
     */
    public function registerProc(int $procId, array $instructions): void
    {
        $this->procs[$procId] = array_values($instructions);
    }

    public function rng(): DeterministicRng
    {
        return $this->rng;
    }

    public function setHeapValue(mixed $value): int
    {
        $id = $this->nextHeapId++;
        $this->heap[$id] = $value;

        return $id;
    }

    public function getHeapValue(int $id): mixed
    {
        return $this->heap[$id] ?? null;
    }

    public function currentTick(): int
    {
        return $this->currentTick;
    }

    /**
     * @return array<int, FiberRecord>
     */
    public function activeFibers(): array
    {
        return array_filter(
            $this->fibers,
            static fn (FiberRecord $f): bool => $f->state !== FiberRecord::STATE_EXITED
        );
    }

    /**
     * @param array<int, mixed> $args
     */
    public function spawnFiber(int $procId, int $selfRef = 0, array $args = [], int $usrRef = 0): int
    {
        $id = $this->nextFiberId++;
        $frame = new CallFrame($procId, 0, $selfRef, $usrRef, array_values($args));
        $this->fibers[$id] = new FiberRecord($id, FiberRecord::STATE_READY, [$frame]);

        return $id;
    }

    public function stepTick(int $tickId, int $instructionBudget = 10_000): int
    {
        $this->currentTick = $tickId;

        // 1. Fire due timers in strict (wake_tick, seq) order.
        foreach ($this->timers->popDue($tickId) as $timer) {
            $this->spawnFiber($timer['proc_id'], $timer['self_ref'], $timer['args']);
        }

        // 2. Wake sleeping fibers in strict (wake_tick, seq) order.
        $sleeping = [];
        foreach ($this->fibers as $fiber) {
            if ($fiber->state === FiberRecord::STATE_SLEEPING && $fiber->wakeTick !== null && $fiber->wakeTick <= $tickId) {
                $sleeping[] = $fiber;
            }
        }
        usort($sleeping, static fn (FiberRecord $a, FiberRecord $b): int => [$a->wakeTick, $a->seq] <=> [$b->wakeTick, $b->seq]);
        foreach ($sleeping as $fiber) {
            $fiber->state = FiberRecord::STATE_READY;
            $fiber->wakeTick = null;
            $fiber->seq = null;
        }

        // 3. Poll fibers waiting on external HostEffects completions.
        foreach ($this->fibers as $fiber) {
            if ($fiber->state === FiberRecord::STATE_WAITING_EFFECT && $fiber->effectId !== null) {
                $result = $this->effects->pollEffect($fiber->effectId);
                if ($result !== null) {
                    $top = $fiber->stack !== [] ? $fiber->stack[array_key_last($fiber->stack)] : null;
                    if ($top !== null && $fiber->effectDstLocal !== null) {
                        $top->locals[$fiber->effectDstLocal] = $result;
                    }
                    $fiber->effectId = null;
                    $fiber->effectDstLocal = null;
                    $fiber->state = FiberRecord::STATE_READY;
                }
            }
        }

        // 4. Execute ready fibers deterministically up to $instructionBudget (TICK_CHECK preemption).
        $executed = 0;
        ksort($this->fibers, SORT_NUMERIC);
        foreach ($this->fibers as $fiber) {
            if ($executed >= $instructionBudget) {
                break;
            }
            if ($fiber->state !== FiberRecord::STATE_READY) {
                continue;
            }
            $executed += $this->runFiber($fiber, $instructionBudget - $executed);
        }

        // Prune exited fibers to keep snapshots compact.
        foreach ($this->fibers as $id => $fiber) {
            if ($fiber->state === FiberRecord::STATE_EXITED) {
                unset($this->fibers[$id]);
            }
        }

        return $executed;
    }

    /**
     * @return array<int, string>
     */
    public function exportSections(): array
    {
        ksort($this->fibers, SORT_NUMERIC);
        $fibersPayload = [
            'next_fiber_id' => $this->nextFiberId,
            'next_sleep_seq' => $this->nextSleepSeq,
            'current_tick' => $this->currentTick,
            'fibers' => array_values(array_map(static fn (FiberRecord $f): array => $f->toArray(), $this->fibers)),
        ];

        $heapPayload = [
            'next_heap_id' => $this->nextHeapId,
            'items' => $this->heap,
        ];

        return [
            SnapshotCodec::TAG_VM_HEAP => json_encode($heapPayload, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR),
            SnapshotCodec::TAG_VM_FIBERS => json_encode($fibersPayload, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR),
            SnapshotCodec::TAG_VM_TIMERS => $this->timers->encode(),
            SnapshotCodec::TAG_VM_SIGNALS => $this->signals->encode(),
            SnapshotCodec::TAG_VM_RNG => $this->rng->encode(),
            SnapshotCodec::TAG_EFFECTS_IO => $this->effects->exportState(),
        ];
    }

    /**
     * @param array<int, string> $sections
     */
    public function importSections(array $sections): void
    {
        if (isset($sections[SnapshotCodec::TAG_VM_HEAP])) {
            $heapData = json_decode($sections[SnapshotCodec::TAG_VM_HEAP], true);
            if (!is_array($heapData) || !isset($heapData['next_heap_id'], $heapData['items'])) {
                throw new InvalidRequestException('Invalid VM_HEAP snapshot section.');
            }
            $this->nextHeapId = (int) $heapData['next_heap_id'];
            $this->heap = [];
            foreach ($heapData['items'] as $k => $v) {
                $this->heap[(int) $k] = $v;
            }
        }

        if (isset($sections[SnapshotCodec::TAG_VM_FIBERS])) {
            $fibersData = json_decode($sections[SnapshotCodec::TAG_VM_FIBERS], true);
            if (!is_array($fibersData) || !isset($fibersData['next_fiber_id'], $fibersData['next_sleep_seq'], $fibersData['fibers'])) {
                throw new InvalidRequestException('Invalid VM_FIBERS snapshot section.');
            }
            $this->nextFiberId = (int) $fibersData['next_fiber_id'];
            $this->nextSleepSeq = (int) $fibersData['next_sleep_seq'];
            $this->currentTick = (int) ($fibersData['current_tick'] ?? 0);
            $this->fibers = [];
            foreach ($fibersData['fibers'] as $entry) {
                $record = FiberRecord::fromArray($entry);
                $this->fibers[$record->id] = $record;
            }
        }

        if (isset($sections[SnapshotCodec::TAG_VM_TIMERS])) {
            $this->timers = TimerQueue::decode($sections[SnapshotCodec::TAG_VM_TIMERS]);
        }
        if (isset($sections[SnapshotCodec::TAG_VM_SIGNALS])) {
            $this->signals = SignalTable::decode($sections[SnapshotCodec::TAG_VM_SIGNALS]);
        }
        if (isset($sections[SnapshotCodec::TAG_VM_RNG])) {
            $this->rng = DeterministicRng::decode($sections[SnapshotCodec::TAG_VM_RNG]);
        }
        if (isset($sections[SnapshotCodec::TAG_EFFECTS_IO])) {
            $this->effects->importState($sections[SnapshotCodec::TAG_EFFECTS_IO]);
        }
    }

    private function runFiber(FiberRecord $fiber, int $budget): int
    {
        $steps = 0;
        while ($steps < $budget && $fiber->state === FiberRecord::STATE_READY) {
            if ($fiber->stack === []) {
                $fiber->state = FiberRecord::STATE_EXITED;
                break;
            }
            $topIndex = array_key_last($fiber->stack);
            $frame = $fiber->stack[$topIndex];
            $code = $this->procs[$frame->procId] ?? null;
            if ($code === null || !isset($code[$frame->pc])) {
                array_pop($fiber->stack);
                continue;
            }

            $insn = $code[$frame->pc];
            $frame->pc++;
            $steps++;

            $op = (string) ($insn['op'] ?? '');
            match ($op) {
                'set_local' => $frame->locals[(string) $insn['dst']] = $this->evalValue($frame, $insn['value'] ?? null),
                'add_local' => $frame->locals[(string) $insn['dst']] =
                    ($frame->locals[(string) $insn['dst']] ?? 0) + $this->evalValue($frame, $insn['value'] ?? 0),
                'rand_local' => $frame->locals[(string) $insn['dst']] =
                    $this->rng->randInt((int) $this->evalValue($frame, $insn['min']), (int) $this->evalValue($frame, $insn['max'])),
                'get_var' => $frame->locals[(string) $insn['dst']] =
                    $this->world->getVar((int) $this->evalTarget($frame, $insn['target'] ?? null), (string) $insn['name']),
                'set_var' => $this->world->setVar(
                    (int) $this->evalTarget($frame, $insn['target'] ?? null),
                    (string) $insn['name'],
                    $this->evalValue($frame, $insn['value'] ?? null)
                ),
                'spawn_entity' => $frame->locals[(string) $insn['dst']] = $this->world->spawnEntity(
                    (int) $this->evalValue($frame, $insn['type_id']),
                    (int) $this->evalValue($frame, $insn['x']),
                    (int) $this->evalValue($frame, $insn['y']),
                    (int) $this->evalValue($frame, $insn['z']),
                    (int) $this->evalValue($frame, $insn['appearance_id'] ?? 0),
                    (int) $this->evalValue($frame, $insn['loc'] ?? 0),
                    is_array($insn['vars'] ?? null) ? $insn['vars'] : []
                ),
                'move_entity' => $this->world->moveEntity(
                    (int) $this->evalTarget($frame, $insn['target'] ?? null),
                    (int) $this->evalValue($frame, $insn['x']),
                    (int) $this->evalValue($frame, $insn['y']),
                    (int) $this->evalValue($frame, $insn['z']),
                    (int) $this->evalValue($frame, $insn['loc'] ?? 0)
                ),
                'sleep' => $this->sleepFiber($fiber, (int) $this->evalValue($frame, $insn['ticks'] ?? 1)),
                'call' => $this->callProc($fiber, $frame, $insn),
                'spawn_fiber' => $this->spawnFiber(
                    (int) $insn['proc_id'],
                    (int) $this->evalTarget($frame, $insn['target'] ?? null),
                    $this->evalArgs($frame, $insn['args'] ?? []),
                    $frame->usrRef
                ),
                'add_timer' => $this->timers->schedule(
                    $this->currentTick + (int) $this->evalValue($frame, $insn['ticks'] ?? 1),
                    (int) $insn['proc_id'],
                    (int) $this->evalTarget($frame, $insn['target'] ?? null),
                    $this->evalArgs($frame, $insn['args'] ?? [])
                ),
                'register_signal' => $this->signals->register(
                    (int) $this->evalTarget($frame, $insn['target'] ?? null),
                    (string) $insn['signal'],
                    (int) $insn['proc_id']
                ),
                'send_signal' => $this->dispatchSignal(
                    (int) $this->evalTarget($frame, $insn['target'] ?? null),
                    (string) $insn['signal'],
                    $this->evalArgs($frame, $insn['args'] ?? []),
                    $frame->usrRef
                ),
                'submit_effect' => $this->suspendOnEffect($fiber, $frame, $insn),
                'emit_chat' => $this->effects->emitChat(
                    (int) $this->evalTarget($frame, $insn['target'] ?? null),
                    (string) $this->evalValue($frame, $insn['message'] ?? '')
                ),
                'jmp_if_lt' => $this->jumpIfLt($frame, $insn),
                'ret' => $this->returnFromFrame($fiber, $this->evalValue($frame, $insn['value'] ?? null)),
                default => throw new InvalidRequestException("Unknown DM VM opcode: {$op}"),
            };
        }

        return $steps;
    }

    private function sleepFiber(FiberRecord $fiber, int $ticks): void
    {
        $fiber->state = FiberRecord::STATE_SLEEPING;
        $fiber->wakeTick = $this->currentTick + max(1, $ticks);
        $fiber->seq = $this->nextSleepSeq++;
    }

    /**
     * @param array<string, mixed> $insn
     */
    private function callProc(FiberRecord $fiber, CallFrame $caller, array $insn): void
    {
        $caller->retLocal = isset($insn['dst']) && is_string($insn['dst']) ? $insn['dst'] : null;
        $callee = new CallFrame(
            (int) $insn['proc_id'],
            0,
            (int) $this->evalTarget($caller, $insn['target'] ?? null),
            $caller->usrRef,
            $this->evalArgs($caller, $insn['args'] ?? []),
            [],
            true,
            null
        );
        $fiber->stack[] = $callee;
    }

    /**
     * @param array<int, mixed> $args
     */
    private function dispatchSignal(int $targetRef, string $signal, array $args, int $usrRef): void
    {
        foreach ($this->signals->handlersFor($targetRef, $signal) as $handlerProcId) {
            $this->spawnFiber($handlerProcId, $targetRef, $args, $usrRef);
        }
    }

    /**
     * @param array<string, mixed> $insn
     */
    private function suspendOnEffect(FiberRecord $fiber, CallFrame $frame, array $insn): void
    {
        $kind = (string) ($insn['kind'] ?? 'http');
        $payload = is_array($insn['payload'] ?? null) ? $insn['payload'] : [];
        $fiber->effectId = $this->effects->submitEffect($kind, $payload);
        $fiber->effectDstLocal = isset($insn['dst']) && is_string($insn['dst']) ? $insn['dst'] : null;
        $fiber->state = FiberRecord::STATE_WAITING_EFFECT;
    }

    /**
     * @param array<string, mixed> $insn
     */
    private function jumpIfLt(CallFrame $frame, array $insn): void
    {
        $left = $this->evalValue($frame, $insn['left'] ?? 0);
        $right = $this->evalValue($frame, $insn['right'] ?? 0);
        if ($left < $right) {
            $frame->pc = (int) $insn['pc'];
        }
    }

    private function returnFromFrame(FiberRecord $fiber, mixed $value): void
    {
        array_pop($fiber->stack);
        if ($fiber->stack === []) {
            $fiber->returnValue = $value;
            $fiber->state = FiberRecord::STATE_EXITED;
            return;
        }
        $caller = $fiber->stack[array_key_last($fiber->stack)];
        if ($caller->retLocal !== null) {
            $caller->locals[$caller->retLocal] = $value;
            $caller->retLocal = null;
        }
    }

    private function evalTarget(CallFrame $frame, mixed $spec): int
    {
        if ($spec === null || $spec === 'self') {
            return $frame->selfRef;
        }
        if ($spec === 'usr') {
            return $frame->usrRef;
        }

        return (int) $this->evalValue($frame, $spec);
    }

    /**
     * @param array<int, mixed> $specs
     * @return array<int, mixed>
     */
    private function evalArgs(CallFrame $frame, array $specs): array
    {
        $out = [];
        foreach ($specs as $spec) {
            $out[] = $this->evalValue($frame, $spec);
        }

        return $out;
    }

    private function evalValue(CallFrame $frame, mixed $spec): mixed
    {
        if (is_array($spec)) {
            if (array_key_exists('local', $spec)) {
                return $frame->locals[(string) $spec['local']] ?? null;
            }
            if (array_key_exists('arg', $spec)) {
                return $frame->args[(int) $spec['arg']] ?? null;
            }
            if (array_key_exists('local_key', $spec)) {
                $container = $frame->locals[(string) $spec['local_key']] ?? null;
                $key = (string) $spec['key'];

                return is_array($container) ? ($container[$key] ?? null) : null;
            }
        }

        return $spec;
    }
}
