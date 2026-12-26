<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

final class CallFrame
{
    /** @var array<int, mixed> Compiled integer-slot locals (internal VM fast path) */
    public array $fastLocals = [];
    public ?int $fastRetSlot = null;
    public bool $slotsSynced = false;

    /**
     * @param array<int, mixed> $args
     * @param array<string, mixed> $locals
     */
    public function __construct(
        public int $procId,
        public int $pc = 0,
        public int $selfRef = 0,
        public int $usrRef = 0,
        public array $args = [],
        public array $locals = [],
        public bool $waitfor = true,
        public ?string $retLocal = null,
    ) {
    }

    /**
     * @return array<string, mixed>
     */
    public function toArray(): array
    {
        return [
            'proc_id' => $this->procId,
            'pc' => $this->pc,
            'self_ref' => $this->selfRef,
            'usr_ref' => $this->usrRef,
            'args' => $this->args,
            'locals' => $this->locals,
            'waitfor' => $this->waitfor,
            'ret_local' => $this->retLocal,
        ];
    }

    /**
     * @param array<string, mixed> $data
     */
    public static function fromArray(array $data): self
    {
        return new self(
            (int) $data['proc_id'],
            (int) ($data['pc'] ?? 0),
            (int) ($data['self_ref'] ?? 0),
            (int) ($data['usr_ref'] ?? 0),
            is_array($data['args'] ?? null) ? array_values($data['args']) : [],
            is_array($data['locals'] ?? null) ? $data['locals'] : [],
            (bool) ($data['waitfor'] ?? true),
            isset($data['ret_local']) && is_string($data['ret_local']) ? $data['ret_local'] : null,
        );
    }
}
