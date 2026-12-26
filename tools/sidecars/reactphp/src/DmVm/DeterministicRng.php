<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use InvalidArgumentException;
use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;

/**
 * Pure SHA-256 CTR deterministic PRNG with zero platform signed-shift ambiguity.
 */
final class DeterministicRng
{
    public function __construct(
        private int $seed = 1,
        private int $counter = 0,
    ) {
    }

    public function nextUint32(): int
    {
        $digest = hash('sha256', pack('qq', $this->seed, $this->counter), true);
        $this->counter++;
        /** @var array{v: int} $u */
        $u = unpack('Nv', substr($digest, 0, 4));

        return $u['v'];
    }

    public function randInt(int $min, int $max): int
    {
        if ($min > $max) {
            throw new InvalidArgumentException("randInt min ({$min}) > max ({$max})");
        }
        if ($min === $max) {
            return $min;
        }
        $span = $max - $min + 1;

        return $min + ($this->nextUint32() % $span);
    }

    public function prob(float $percent): bool
    {
        if ($percent <= 0.0) {
            return false;
        }
        if ($percent >= 100.0) {
            return true;
        }

        return ($this->nextUint32() / 4294967296.0) * 100.0 < $percent;
    }

    public function stateHash(): string
    {
        return SnapshotCodec::hash64($this->encode());
    }

    public function encode(): string
    {
        return json_encode(['seed' => $this->seed, 'counter' => $this->counter], JSON_THROW_ON_ERROR);
    }

    public static function decode(string $bytes): self
    {
        $data = json_decode($bytes, true);
        if (!is_array($data) || !isset($data['seed'], $data['counter']) || !is_int($data['seed']) || !is_int($data['counter'])) {
            throw new InvalidRequestException('Invalid DeterministicRng payload.');
        }

        return new self($data['seed'], $data['counter']);
    }
}
