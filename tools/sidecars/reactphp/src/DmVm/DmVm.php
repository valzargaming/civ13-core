<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;
use SplMinHeap;

/**
 * Deterministic serializable DM IR virtual machine using explicit CallFrame DTO stacks (no native PHP Fiber).
 * Instructions are pre-compiled to integer opcodes and integer local register slots in registerProc().
 */
final class DmVm
{
    private const OP_SET_LOCAL = 1;
    private const OP_ADD_LOCAL = 2;
    private const OP_RAND_LOCAL = 3;
    private const OP_GET_VAR = 4;
    private const OP_SET_VAR = 5;
    private const OP_SPAWN_ENTITY = 6;
    private const OP_MOVE_ENTITY = 7;
    private const OP_SLEEP = 8;
    private const OP_CALL = 9;
    private const OP_SPAWN_FIBER = 10;
    private const OP_ADD_TIMER = 11;
    private const OP_REGISTER_SIGNAL = 12;
    private const OP_SEND_SIGNAL = 13;
    private const OP_SUBMIT_EFFECT = 14;
    private const OP_EMIT_CHAT = 15;
    private const OP_JMP_IF_LT = 16;
    private const OP_RET = 17;

    private const VAL_LOCAL = 1;
    private const VAL_ARG = 2;
    private const VAL_LOCAL_KEY = 3;
    private const VAL_LITERAL = 4;

    private const TARGET_SELF = -1;
    private const TARGET_USR = -2;

    /** @var array<int, list<array<int, mixed>>> Pre-compiled integer-opcode instructions per procId */
    private array $procs = [];
    /** @var array<int, list<string>> Local slot index => local name per procId */
    private array $procLocalNames = [];
    /** @var array<int, array<string, int>> Local name => slot index per procId */
    private array $procLocalSlots = [];

    /** @var array<int, FiberRecord> */
    private array $fibers = [];
    private SplMinHeap $readyHeap;
    /** @var array<int, true> */
    private array $inReadyQueue = [];
    private SplMinHeap $sleepHeap;
    /** @var array<int, int> Fiber ID => Fiber ID for fibers waiting on external HostEffects */
    private array $waitingEffects = [];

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
        $this->readyHeap = new SplMinHeap();
        $this->sleepHeap = new SplMinHeap();
    }

    /**
     * @param list<array<string, mixed>> $instructions
     */
    public function registerProc(int $procId, array $instructions): void
    {
        $names = [];
        $slots = [];
        $compiled = [];

        $internSlot = static function (string $name) use (&$names, &$slots): int {
            $slot = $slots[$name] ?? null;
            if ($slot !== null) {
                return $slot;
            }
            $slot = count($names);
            $names[] = $name;
            $slots[$name] = $slot;

            return $slot;
        };

        $compileVal = static function (mixed $spec) use ($internSlot): mixed {
            if (!is_array($spec)) {
                return $spec;
            }
            if (array_key_exists('local', $spec)) {
                return [self::VAL_LOCAL, $internSlot((string) $spec['local'])];
            }
            if (array_key_exists('arg', $spec)) {
                return [self::VAL_ARG, (int) $spec['arg']];
            }
            if (array_key_exists('local_key', $spec)) {
                return [self::VAL_LOCAL_KEY, $internSlot((string) $spec['local_key']), (string) $spec['key']];
            }

            return [self::VAL_LITERAL, $spec];
        };

        $compileTarget = static function (mixed $spec) use ($compileVal): mixed {
            if ($spec === null || $spec === 'self') {
                return self::TARGET_SELF;
            }
            if ($spec === 'usr') {
                return self::TARGET_USR;
            }

            return $compileVal($spec);
        };

        $compileArgs = static function (mixed $specs) use ($compileVal): array {
            if (!is_array($specs)) {
                return [];
            }
            $out = [];
            foreach ($specs as $spec) {
                $out[] = $compileVal($spec);
            }

            return $out;
        };

        foreach (array_values($instructions) as $insn) {
            $op = (string) ($insn['op'] ?? '');
            $compiled[] = match ($op) {
                'set_local' => [
                    self::OP_SET_LOCAL,
                    $internSlot((string) $insn['dst']),
                    $compileVal($insn['value'] ?? null),
                ],
                'add_local' => [
                    self::OP_ADD_LOCAL,
                    $internSlot((string) $insn['dst']),
                    $compileVal($insn['value'] ?? 0),
                ],
                'rand_local' => [
                    self::OP_RAND_LOCAL,
                    $internSlot((string) $insn['dst']),
                    $compileVal($insn['min']),
                    $compileVal($insn['max']),
                ],
                'get_var' => [
                    self::OP_GET_VAR,
                    $internSlot((string) $insn['dst']),
                    $compileTarget($insn['target'] ?? null),
                    (string) $insn['name'],
                ],
                'set_var' => [
                    self::OP_SET_VAR,
                    $compileTarget($insn['target'] ?? null),
                    (string) $insn['name'],
                    $compileVal($insn['value'] ?? null),
                ],
                'spawn_entity' => [
                    self::OP_SPAWN_ENTITY,
                    $internSlot((string) $insn['dst']),
                    $compileVal($insn['type_id']),
                    $compileVal($insn['x']),
                    $compileVal($insn['y']),
                    $compileVal($insn['z']),
                    $compileVal($insn['appearance_id'] ?? 0),
                    $compileVal($insn['loc'] ?? 0),
                    is_array($insn['vars'] ?? null) ? $insn['vars'] : [],
                ],
                'move_entity' => [
                    self::OP_MOVE_ENTITY,
                    $compileTarget($insn['target'] ?? null),
                    $compileVal($insn['x']),
                    $compileVal($insn['y']),
                    $compileVal($insn['z']),
                    $compileVal($insn['loc'] ?? 0),
                ],
                'sleep' => [
                    self::OP_SLEEP,
                    $compileVal($insn['ticks'] ?? 1),
                ],
                'call' => [
                    self::OP_CALL,
                    (int) $insn['proc_id'],
                    $compileTarget($insn['target'] ?? null),
                    $compileArgs($insn['args'] ?? []),
                    isset($insn['dst']) && is_string($insn['dst']) ? $internSlot($insn['dst']) : null,
                    isset($insn['dst']) && is_string($insn['dst']) ? $insn['dst'] : null,
                ],
                'spawn_fiber' => [
                    self::OP_SPAWN_FIBER,
                    (int) $insn['proc_id'],
                    $compileTarget($insn['target'] ?? null),
                    $compileArgs($insn['args'] ?? []),
                ],
                'add_timer' => [
                    self::OP_ADD_TIMER,
                    $compileVal($insn['ticks'] ?? 1),
                    (int) $insn['proc_id'],
                    $compileTarget($insn['target'] ?? null),
                    $compileArgs($insn['args'] ?? []),
                ],
                'register_signal' => [
                    self::OP_REGISTER_SIGNAL,
                    $compileTarget($insn['target'] ?? null),
                    (string) $insn['signal'],
                    (int) $insn['proc_id'],
                ],
                'send_signal' => [
                    self::OP_SEND_SIGNAL,
                    $compileTarget($insn['target'] ?? null),
                    (string) $insn['signal'],
                    $compileArgs($insn['args'] ?? []),
                ],
                'submit_effect' => [
                    self::OP_SUBMIT_EFFECT,
                    (string) ($insn['kind'] ?? 'http'),
                    is_array($insn['payload'] ?? null) ? $insn['payload'] : [],
                    isset($insn['dst']) && is_string($insn['dst']) ? $insn['dst'] : null,
                ],
                'emit_chat' => [
                    self::OP_EMIT_CHAT,
                    $compileTarget($insn['target'] ?? null),
                    $compileVal($insn['message'] ?? ''),
                ],
                'jmp_if_lt' => [
                    self::OP_JMP_IF_LT,
                    $compileVal($insn['left'] ?? 0),
                    $compileVal($insn['right'] ?? 0),
                    (int) $insn['pc'],
                ],
                'ret' => [
                    self::OP_RET,
                    $compileVal($insn['value'] ?? null),
                ],
                default => throw new InvalidRequestException("Unknown DM VM opcode: {$op}"),
            };
        }

        $this->procs[$procId] = $compiled;
        $this->procLocalNames[$procId] = $names;
        $this->procLocalSlots[$procId] = $slots;

        // If any live frames already exist for this procId (e.g. post-restore registration), resync lazily.
        foreach ($this->fibers as $fiber) {
            foreach ($fiber->stack as $frame) {
                if ($frame->procId === $procId) {
                    $this->syncSlotsToLocals($frame);
                    $frame->slotsSynced = false;
                }
            }
        }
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
        $frame->slotsSynced = true;
        $this->fibers[$id] = new FiberRecord($id, FiberRecord::STATE_READY, [$frame]);
        $this->enqueueReady($id);

        return $id;
    }

    public function stepTick(int $tickId, int $instructionBudget = 10_000): int
    {
        $this->currentTick = $tickId;

        // 1. Fire due timers in strict (wake_tick, seq) order.
        foreach ($this->timers->popDue($tickId) as $timer) {
            $this->spawnFiber($timer['proc_id'], $timer['self_ref'], $timer['args']);
        }

        // 2. Wake sleeping fibers in strict (wake_tick, seq) order via min-heap.
        while (!$this->sleepHeap->isEmpty()) {
            /** @var array{0: int, 1: int, 2: int} $top */
            $top = $this->sleepHeap->top();
            if ($top[0] > $tickId) {
                break;
            }
            $this->sleepHeap->extract();
            $fiber = $this->fibers[$top[2]] ?? null;
            if (
                $fiber === null
                || $fiber->state !== FiberRecord::STATE_SLEEPING
                || $fiber->wakeTick !== $top[0]
                || $fiber->seq !== $top[1]
            ) {
                continue;
            }
            $fiber->state = FiberRecord::STATE_READY;
            $fiber->wakeTick = null;
            $fiber->seq = null;
            $this->enqueueReady($fiber->id);
        }

        // 3. Poll only fibers waiting on external HostEffects completions.
        if ($this->waitingEffects !== []) {
            foreach ($this->waitingEffects as $fiberId) {
                $fiber = $this->fibers[$fiberId] ?? null;
                if ($fiber === null || $fiber->state !== FiberRecord::STATE_WAITING_EFFECT || $fiber->effectId === null) {
                    unset($this->waitingEffects[$fiberId]);
                    continue;
                }
                $result = $this->effects->pollEffect($fiber->effectId);
                if ($result !== null) {
                    $top = $fiber->stack !== [] ? $fiber->stack[array_key_last($fiber->stack)] : null;
                    if ($top !== null && $fiber->effectDstLocal !== null) {
                        $top->locals[$fiber->effectDstLocal] = $result;
                        if ($top->slotsSynced) {
                            $slot = $this->procLocalSlots[$top->procId][$fiber->effectDstLocal] ?? null;
                            if ($slot !== null) {
                                $top->fastLocals[$slot] = $result;
                            }
                        }
                    }
                    $fiber->effectId = null;
                    $fiber->effectDstLocal = null;
                    $fiber->state = FiberRecord::STATE_READY;
                    unset($this->waitingEffects[$fiberId]);
                    $this->enqueueReady($fiberId);
                }
            }
        }

        // 4. Execute ready fibers in strict ascending fiber ID order up to $instructionBudget.
        // Snapshot the current tick's ready set so fibers spawned mid-tick wait until the next tick,
        // matching the previous ksort()+foreach value semantics.
        $toRun = [];
        while (!$this->readyHeap->isEmpty()) {
            /** @var int $fid */
            $fid = $this->readyHeap->extract();
            unset($this->inReadyQueue[$fid]);
            $toRun[] = $fid;
        }

        $executed = 0;
        $requeue = [];
        foreach ($toRun as $fid) {
            $fiber = $this->fibers[$fid] ?? null;
            if ($fiber === null || $fiber->state === FiberRecord::STATE_EXITED) {
                unset($this->fibers[$fid]);
                continue;
            }
            if ($fiber->state !== FiberRecord::STATE_READY) {
                continue;
            }
            if ($executed >= $instructionBudget) {
                $requeue[] = $fid;
                continue;
            }
            $executed += $this->runFiber($fiber, $instructionBudget - $executed);
            if ($fiber->state === FiberRecord::STATE_EXITED) {
                unset($this->fibers[$fid]);
            } elseif ($fiber->state === FiberRecord::STATE_READY) {
                $requeue[] = $fid;
            }
        }

        foreach ($requeue as $fid) {
            $this->enqueueReady($fid);
        }

        return $executed;
    }

    /**
     * @return array<int, string>
     */
    public function exportSections(): array
    {
        ksort($this->fibers, SORT_NUMERIC);
        foreach ($this->fibers as $fiber) {
            foreach ($fiber->stack as $frame) {
                $this->syncSlotsToLocals($frame);
            }
        }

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
            $this->readyHeap = new SplMinHeap();
            $this->inReadyQueue = [];
            $this->sleepHeap = new SplMinHeap();
            $this->waitingEffects = [];

            foreach ($fibersData['fibers'] as $entry) {
                $record = FiberRecord::fromArray($entry);
                $this->fibers[$record->id] = $record;
                if ($record->state === FiberRecord::STATE_READY) {
                    $this->enqueueReady($record->id);
                } elseif ($record->state === FiberRecord::STATE_SLEEPING && $record->wakeTick !== null && $record->seq !== null) {
                    $this->sleepHeap->insert([$record->wakeTick, $record->seq, $record->id]);
                } elseif ($record->state === FiberRecord::STATE_WAITING_EFFECT && $record->effectId !== null) {
                    $this->waitingEffects[$record->id] = $record->id;
                }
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

    private function enqueueReady(int $fiberId): void
    {
        if (isset($this->inReadyQueue[$fiberId])) {
            return;
        }
        $this->inReadyQueue[$fiberId] = true;
        $this->readyHeap->insert($fiberId);
    }

    private function syncLocalsToSlots(CallFrame $frame): void
    {
        $slots = $this->procLocalSlots[$frame->procId] ?? null;
        $frame->fastLocals = [];
        if ($slots !== null) {
            foreach ($frame->locals as $name => $val) {
                $slot = $slots[$name] ?? null;
                if ($slot !== null) {
                    $frame->fastLocals[$slot] = $val;
                }
            }
            $frame->fastRetSlot = $frame->retLocal !== null ? ($slots[$frame->retLocal] ?? null) : null;
        } else {
            $frame->fastRetSlot = null;
        }
        $frame->slotsSynced = true;
    }

    private function syncSlotsToLocals(CallFrame $frame): void
    {
        if (!$frame->slotsSynced) {
            return;
        }
        $names = $this->procLocalNames[$frame->procId] ?? null;
        if ($names === null) {
            return;
        }
        foreach ($frame->fastLocals as $slot => $val) {
            if (isset($names[$slot])) {
                $frame->locals[$names[$slot]] = $val;
            }
        }
    }

    private function runFiber(FiberRecord $fiber, int $budget): int
    {
        $steps = 0;
        $stack = &$fiber->stack;
        $topIndex = array_key_last($stack);
        if ($topIndex === null) {
            $fiber->state = FiberRecord::STATE_EXITED;
            return 0;
        }
        $frame = $stack[$topIndex];
        if (!$frame->slotsSynced) {
            $this->syncLocalsToSlots($frame);
        }
        $code = $this->procs[$frame->procId] ?? null;
        $fastLocals = &$frame->fastLocals;
        $pc = $frame->pc;

        while ($steps < $budget && $fiber->state === FiberRecord::STATE_READY) {
            if ($code === null || !isset($code[$pc])) {
                $frame->pc = $pc;
                array_pop($stack);
                if ($stack === []) {
                    $fiber->state = FiberRecord::STATE_EXITED;
                    break;
                }
                $topIndex = array_key_last($stack);
                $frame = $stack[$topIndex];
                if (!$frame->slotsSynced) {
                    $this->syncLocalsToSlots($frame);
                }
                $code = $this->procs[$frame->procId] ?? null;
                $fastLocals = &$frame->fastLocals;
                $pc = $frame->pc;
                continue;
            }

            $insn = $code[$pc];
            $pc++;
            $steps++;

            $op = $insn[0];
            if ($op === self::OP_ADD_LOCAL) {
                $slot = $insn[1];
                $vSpec = $insn[2];
                $val = is_array($vSpec)
                    ? ($vSpec[0] === self::VAL_LOCAL ? ($fastLocals[$vSpec[1]] ?? null) : $this->evalCompiledArray($frame, $fastLocals, $vSpec))
                    : $vSpec;
                $fastLocals[$slot] = ($fastLocals[$slot] ?? 0) + $val;
                continue;
            }
            if ($op === self::OP_JMP_IF_LT) {
                $lSpec = $insn[1];
                $rSpec = $insn[2];
                $left = is_array($lSpec)
                    ? ($lSpec[0] === self::VAL_LOCAL ? ($fastLocals[$lSpec[1]] ?? null) : $this->evalCompiledArray($frame, $fastLocals, $lSpec))
                    : $lSpec;
                $right = is_array($rSpec)
                    ? ($rSpec[0] === self::VAL_LOCAL ? ($fastLocals[$rSpec[1]] ?? null) : $this->evalCompiledArray($frame, $fastLocals, $rSpec))
                    : $rSpec;
                if ($left < $right) {
                    $pc = $insn[3];
                }
                continue;
            }
            if ($op === self::OP_SET_LOCAL) {
                $vSpec = $insn[2];
                $fastLocals[$insn[1]] = is_array($vSpec)
                    ? ($vSpec[0] === self::VAL_LOCAL ? ($fastLocals[$vSpec[1]] ?? null) : $this->evalCompiledArray($frame, $fastLocals, $vSpec))
                    : $vSpec;
                continue;
            }

            // Persist current frame cursor for ops that may switch frames, sleep, wait, or exit.
            $frame->pc = $pc;

            switch ($op) {
                case self::OP_RAND_LOCAL:
                    $minSpec = $insn[2];
                    $maxSpec = $insn[3];
                    $min = (int) (is_array($minSpec) ? $this->evalCompiledArray($frame, $fastLocals, $minSpec) : $minSpec);
                    $max = (int) (is_array($maxSpec) ? $this->evalCompiledArray($frame, $fastLocals, $maxSpec) : $maxSpec);
                    $fastLocals[$insn[1]] = $this->rng->randInt($min, $max);
                    break;
                case self::OP_GET_VAR:
                    $fastLocals[$insn[1]] = $this->world->getVar(
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[2]),
                        $insn[3]
                    );
                    break;
                case self::OP_SET_VAR:
                    $vSpec = $insn[3];
                    $this->world->setVar(
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[1]),
                        $insn[2],
                        is_array($vSpec) ? $this->evalCompiledArray($frame, $fastLocals, $vSpec) : $vSpec
                    );
                    break;
                case self::OP_SPAWN_ENTITY:
                    $fastLocals[$insn[1]] = $this->world->spawnEntity(
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[2]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[3]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[4]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[5]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[6]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[7]),
                        $insn[8]
                    );
                    break;
                case self::OP_MOVE_ENTITY:
                    $this->world->moveEntity(
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[1]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[2]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[3]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[4]),
                        (int) $this->evalCompiled($frame, $fastLocals, $insn[5])
                    );
                    break;
                case self::OP_SLEEP:
                    $ticks = (int) $this->evalCompiled($frame, $fastLocals, $insn[1]);
                    $fiber->state = FiberRecord::STATE_SLEEPING;
                    $fiber->wakeTick = $this->currentTick + max(1, $ticks);
                    $fiber->seq = $this->nextSleepSeq++;
                    $this->sleepHeap->insert([$fiber->wakeTick, $fiber->seq, $fiber->id]);
                    break;
                case self::OP_CALL:
                    $frame->fastRetSlot = $insn[4];
                    $frame->retLocal = $insn[5];
                    $callee = new CallFrame(
                        $insn[1],
                        0,
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[2]),
                        $frame->usrRef,
                        $this->evalCompiledArgs($frame, $fastLocals, $insn[3]),
                        [],
                        true,
                        null
                    );
                    $callee->slotsSynced = true;
                    $stack[] = $callee;
                    $frame = $callee;
                    $code = $this->procs[$frame->procId] ?? null;
                    $fastLocals = &$frame->fastLocals;
                    $pc = 0;
                    break;
                case self::OP_SPAWN_FIBER:
                    $this->spawnFiber(
                        $insn[1],
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[2]),
                        $this->evalCompiledArgs($frame, $fastLocals, $insn[3]),
                        $frame->usrRef
                    );
                    break;
                case self::OP_ADD_TIMER:
                    $this->timers->schedule(
                        $this->currentTick + (int) $this->evalCompiled($frame, $fastLocals, $insn[1]),
                        $insn[2],
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[3]),
                        $this->evalCompiledArgs($frame, $fastLocals, $insn[4])
                    );
                    break;
                case self::OP_REGISTER_SIGNAL:
                    $this->signals->register(
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[1]),
                        $insn[2],
                        $insn[3]
                    );
                    break;
                case self::OP_SEND_SIGNAL:
                    $targetRef = $this->evalCompiledTarget($frame, $fastLocals, $insn[1]);
                    $args = $this->evalCompiledArgs($frame, $fastLocals, $insn[3]);
                    foreach ($this->signals->handlersFor($targetRef, $insn[2]) as $handlerProcId) {
                        $this->spawnFiber($handlerProcId, $targetRef, $args, $frame->usrRef);
                    }
                    break;
                case self::OP_SUBMIT_EFFECT:
                    $fiber->effectId = $this->effects->submitEffect($insn[1], $insn[2]);
                    $fiber->effectDstLocal = $insn[3];
                    $fiber->state = FiberRecord::STATE_WAITING_EFFECT;
                    $this->waitingEffects[$fiber->id] = $fiber->id;
                    break;
                case self::OP_EMIT_CHAT:
                    $this->effects->emitChat(
                        $this->evalCompiledTarget($frame, $fastLocals, $insn[1]),
                        (string) $this->evalCompiled($frame, $fastLocals, $insn[2])
                    );
                    break;
                case self::OP_RET:
                    $val = $this->evalCompiled($frame, $fastLocals, $insn[1]);
                    array_pop($stack);
                    if ($stack === []) {
                        $fiber->returnValue = $val;
                        $fiber->state = FiberRecord::STATE_EXITED;
                        break;
                    }
                    $caller = $stack[array_key_last($stack)];
                    if (!$caller->slotsSynced) {
                        $this->syncLocalsToSlots($caller);
                    }
                    if ($caller->fastRetSlot !== null) {
                        $caller->fastLocals[$caller->fastRetSlot] = $val;
                        $caller->fastRetSlot = null;
                        $caller->retLocal = null;
                    } elseif ($caller->retLocal !== null) {
                        $caller->locals[$caller->retLocal] = $val;
                        $slot = $this->procLocalSlots[$caller->procId][$caller->retLocal] ?? null;
                        if ($slot !== null) {
                            $caller->fastLocals[$slot] = $val;
                        }
                        $caller->retLocal = null;
                    }
                    $frame = $caller;
                    $code = $this->procs[$frame->procId] ?? null;
                    $fastLocals = &$frame->fastLocals;
                    $pc = $frame->pc;
                    break;
                default:
                    throw new InvalidRequestException("Unknown compiled DM VM opcode: {$op}");
            }
        }

        $frame->pc = $pc;

        return $steps;
    }

    /**
     * @param array<int, mixed> $fastLocals
     */
    private function evalCompiled(CallFrame $frame, array &$fastLocals, mixed $spec): mixed
    {
        return is_array($spec) ? $this->evalCompiledArray($frame, $fastLocals, $spec) : $spec;
    }

    /**
     * @param array<int, mixed> $fastLocals
     * @param array<int, mixed> $spec
     */
    private function evalCompiledArray(CallFrame $frame, array &$fastLocals, array $spec): mixed
    {
        return match ($spec[0]) {
            self::VAL_LOCAL => $fastLocals[$spec[1]] ?? null,
            self::VAL_ARG => $frame->args[$spec[1]] ?? null,
            self::VAL_LOCAL_KEY => is_array($c = ($fastLocals[$spec[1]] ?? null)) ? ($c[$spec[2]] ?? null) : null,
            self::VAL_LITERAL => $spec[1],
            default => $spec,
        };
    }

    /**
     * @param array<int, mixed> $fastLocals
     */
    private function evalCompiledTarget(CallFrame $frame, array &$fastLocals, mixed $spec): int
    {
        if ($spec === self::TARGET_SELF) {
            return $frame->selfRef;
        }
        if ($spec === self::TARGET_USR) {
            return $frame->usrRef;
        }

        return (int) (is_array($spec) ? $this->evalCompiledArray($frame, $fastLocals, $spec) : $spec);
    }

    /**
     * @param array<int, mixed> $fastLocals
     * @param list<mixed> $specs
     * @return list<mixed>
     */
    private function evalCompiledArgs(CallFrame $frame, array &$fastLocals, array $specs): array
    {
        if ($specs === []) {
            return [];
        }
        $out = [];
        foreach ($specs as $spec) {
            $out[] = is_array($spec) ? $this->evalCompiledArray($frame, $fastLocals, $spec) : $spec;
        }

        return $out;
    }
}
