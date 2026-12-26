<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

final class FiberRecord
{
    public const STATE_READY = 'ready';
    public const STATE_SLEEPING = 'sleeping';
    public const STATE_WAITING_EFFECT = 'waiting_effect';
    public const STATE_EXITED = 'exited';

    /**
     * @param list<CallFrame> $stack
     */
    public function __construct(
        public int $id,
        public string $state = self::STATE_READY,
        public array $stack = [],
        public ?int $wakeTick = null,
        public ?int $seq = null,
        public ?int $effectId = null,
        public ?string $effectDstLocal = null,
        public mixed $returnValue = null,
    ) {
    }

    /**
     * @return array<string, mixed>
     */
    public function toArray(): array
    {
        return [
            'id' => $this->id,
            'state' => $this->state,
            'stack' => array_map(static fn (CallFrame $f): array => $f->toArray(), $this->stack),
            'wake_tick' => $this->wakeTick,
            'seq' => $this->seq,
            'effect_id' => $this->effectId,
            'effect_dst_local' => $this->effectDstLocal,
            'return_value' => $this->returnValue,
        ];
    }

    /**
     * @param array<string, mixed> $data
     */
    public static function fromArray(array $data): self
    {
        $stack = [];
        foreach ($data['stack'] ?? [] as $frameData) {
            $stack[] = CallFrame::fromArray($frameData);
        }

        return new self(
            (int) $data['id'],
            (string) ($data['state'] ?? self::STATE_READY),
            $stack,
            isset($data['wake_tick']) ? (int) $data['wake_tick'] : null,
            isset($data['seq']) ? (int) $data['seq'] : null,
            isset($data['effect_id']) ? (int) $data['effect_id'] : null,
            isset($data['effect_dst_local']) && is_string($data['effect_dst_local']) ? $data['effect_dst_local'] : null,
            $data['return_value'] ?? null,
        );
    }
}
