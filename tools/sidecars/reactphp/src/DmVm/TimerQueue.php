<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use Civ13Core\Sidecars\InvalidRequestException;
use SplMinHeap;

/**
 * Deterministic (wake_tick, seq) timer queue backed by SplMinHeap.
 */
final class TimerQueue
{
    private SplMinHeap $heap;
    private int $nextSeq = 1;

    public function __construct()
    {
        $this->heap = new SplMinHeap();
    }

    /**
     * @param array<int, mixed> $args
     */
    public function schedule(int $wakeTick, int $procId, int $selfRef = 0, array $args = []): int
    {
        $seq = $this->nextSeq++;
        $this->heap->insert([
            $wakeTick,
            $seq,
            [
                'wake_tick' => $wakeTick,
                'seq' => $seq,
                'proc_id' => $procId,
                'self_ref' => $selfRef,
                'args' => array_values($args),
            ],
        ]);

        return $seq;
    }

    /**
     * @return list<array{wake_tick: int, seq: int, proc_id: int, self_ref: int, args: array<int, mixed>}>
     */
    public function popDue(int $currentTick): array
    {
        $due = [];
        while (!$this->heap->isEmpty()) {
            /** @var array{0: int, 1: int, 2: array{wake_tick: int, seq: int, proc_id: int, self_ref: int, args: array<int, mixed>}} $top */
            $top = $this->heap->top();
            if ($top[0] > $currentTick) {
                break;
            }
            $this->heap->extract();
            $due[] = $top[2];
        }

        return $due;
    }

    public function count(): int
    {
        return $this->heap->count();
    }

    public function encode(): string
    {
        $clone = clone $this->heap;
        $entries = [];
        while (!$clone->isEmpty()) {
            /** @var array{0: int, 1: int, 2: array<string, mixed>} $item */
            $item = $clone->extract();
            $entries[] = $item[2];
        }

        return json_encode([
            'next_seq' => $this->nextSeq,
            'entries' => $entries,
        ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    public static function decode(string $bytes): self
    {
        $data = json_decode($bytes, true);
        if (!is_array($data) || !isset($data['next_seq'], $data['entries']) || !is_array($data['entries'])) {
            throw new InvalidRequestException('Invalid TimerQueue payload.');
        }

        $queue = new self();
        $queue->nextSeq = (int) $data['next_seq'];
        foreach ($data['entries'] as $entry) {
            $queue->heap->insert([
                (int) $entry['wake_tick'],
                (int) $entry['seq'],
                [
                    'wake_tick' => (int) $entry['wake_tick'],
                    'seq' => (int) $entry['seq'],
                    'proc_id' => (int) $entry['proc_id'],
                    'self_ref' => (int) ($entry['self_ref'] ?? 0),
                    'args' => is_array($entry['args'] ?? null) ? array_values($entry['args']) : [],
                ],
            ]);
        }

        return $queue;
    }
}
