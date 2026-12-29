<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use InvalidArgumentException;
use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;

/**
 * Fast pure-integer deterministic PRNG: xoshiro128++ seeded via exact 64-bit SplitMix64.
 * All state words are unsigned 32-bit integers (0..0xFFFFFFFF) for zero platform signed-shift ambiguity.
 */
final class DeterministicRng
{
    private int $s0;
    private int $s1;
    private int $s2;
    private int $s3;

    public function __construct(
        private int $seed = 1,
        private int $counter = 0,
        ?array $state = null,
    ) {
        if ($state !== null) {
            if (count($state) !== 4) {
                throw new InvalidArgumentException('DeterministicRng state must contain 4 integers.');
            }
            $this->s0 = $state[0] & 0xFFFFFFFF;
            $this->s1 = $state[1] & 0xFFFFFFFF;
            $this->s2 = $state[2] & 0xFFFFFFFF;
            $this->s3 = $state[3] & 0xFFFFFFFF;
            if (($this->s0 | $this->s1 | $this->s2 | $this->s3) === 0) {
                $this->s0 = 1;
            }
            return;
        }

        if ($this->counter < 0) {
            throw new InvalidArgumentException("DeterministicRng counter must be >= 0, got {$this->counter}");
        }

        [$this->s0, $this->s1, $this->s2, $this->s3] = self::seedFromSplitMix64($this->seed);
        $target = $this->counter;
        $this->counter = 0;
        for ($i = 0; $i < $target; $i++) {
            $this->nextUint32();
        }
    }

    public function nextUint32(): int
    {
        $s0 = $this->s0;
        $s3 = $this->s3;
        $sum = ($s0 + $s3) & 0xFFFFFFFF;
        $res = (((($sum << 7) | ($sum >> 25)) & 0xFFFFFFFF) + $s0) & 0xFFFFFFFF;

        $t = ($this->s1 << 9) & 0xFFFFFFFF;
        $s2 = $this->s2 ^ $s0;
        $s3 ^= $this->s1;
        $s1 = $this->s1 ^ $s2;
        $s0 ^= $s3;
        $s2 ^= $t;
        $s3 = (($s3 << 11) | ($s3 >> 21)) & 0xFFFFFFFF;

        $this->s0 = $s0;
        $this->s1 = $s1;
        $this->s2 = $s2;
        $this->s3 = $s3;
        $this->counter++;

        return $res;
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
        return json_encode([
            'seed' => $this->seed,
            'counter' => $this->counter,
            'state' => [$this->s0, $this->s1, $this->s2, $this->s3],
        ], JSON_THROW_ON_ERROR);
    }

    public static function decode(string $bytes): self
    {
        $data = json_decode($bytes, true);
        if (
            !is_array($data)
            || !isset($data['seed'], $data['counter'])
            || !is_int($data['seed'])
            || !is_int($data['counter'])
            || $data['counter'] < 0
        ) {
            throw new InvalidRequestException('Invalid DeterministicRng payload.');
        }

        $state = null;
        if (array_key_exists('state', $data)) {
            if (!is_array($data['state']) || count($data['state']) !== 4) {
                throw new InvalidRequestException('Invalid DeterministicRng state payload.');
            }
            $state = [];
            foreach ($data['state'] as $word) {
                if (!is_int($word)) {
                    throw new InvalidRequestException('Invalid DeterministicRng state word.');
                }
                $state[] = $word & 0xFFFFFFFF;
            }
        }

        return new self($data['seed'], $data['counter'], $state);
    }

    /**
     * Exact 64-bit SplitMix64 seeding returning 4 non-zero unsigned 32-bit state words.
     * Uses 16-bit limbs for multiplication and 32-bit halves for addition to avoid PHP float overflow.
     *
     * @return array{0: int, 1: int, 2: int, 3: int}
     */
    private static function seedFromSplitMix64(int $seed): array
    {
        $x = $seed;
        $z1 = self::splitMix64Next($x);
        $z2 = self::splitMix64Next($x);

        $s0 = $z1 & 0xFFFFFFFF;
        $s1 = ($z1 >> 32) & 0xFFFFFFFF;
        $s2 = $z2 & 0xFFFFFFFF;
        $s3 = ($z2 >> 32) & 0xFFFFFFFF;
        if (($s0 | $s1 | $s2 | $s3) === 0) {
            $s0 = 1;
        }

        return [$s0, $s1, $s2, $s3];
    }

    private static function splitMix64Next(int &$state): int
    {
        // + 0x9E3779B97F4A7C15 mod 2^64
        $state = self::add64($state, 0x7F4A7C15, 0x9E3779B9);
        $z = $state;
        // z = (z ^ (z >>> 30)) * 0xBF58476D1CE4E5B9
        $z ^= ($z >> 30) & 0x3FFFFFFFF;
        $z = self::mul64Limbs($z, 0xE5B9, 0x1CE4, 0x476D, 0xBF58);
        // z = (z ^ (z >>> 27)) * 0x94D049BB133111EB
        $z ^= ($z >> 27) & 0x1FFFFFFFFF;
        $z = self::mul64Limbs($z, 0x11EB, 0x1331, 0x49BB, 0x94D0);
        // z = z ^ (z >>> 31)
        return $z ^ (($z >> 31) & 0x1FFFFFFFF);
    }

    private static function add64(int $a, int $bLo, int $bHi): int
    {
        $lo = ($a & 0xFFFFFFFF) + $bLo;
        $hi = (($a >> 32) & 0xFFFFFFFF) + $bHi + ($lo >> 32);

        return (($hi & 0xFFFFFFFF) << 32) | ($lo & 0xFFFFFFFF);
    }

    private static function mul64Limbs(int $x, int $c0, int $c1, int $c2, int $c3): int
    {
        $x0 = $x & 0xFFFF;
        $x1 = ($x >> 16) & 0xFFFF;
        $x2 = ($x >> 32) & 0xFFFF;
        $x3 = ($x >> 48) & 0xFFFF;

        $t0 = $x0 * $c0;
        $t1 = ($t0 >> 16) + $x0 * $c1 + $x1 * $c0;
        $t2 = ($t1 >> 16) + $x0 * $c2 + $x1 * $c1 + $x2 * $c0;
        $t3 = ($t2 >> 16) + $x0 * $c3 + $x1 * $c2 + $x2 * $c1 + $x3 * $c0;

        return (($t3 & 0xFFFF) << 48)
            | (($t2 & 0xFFFF) << 32)
            | (($t1 & 0xFFFF) << 16)
            | ($t0 & 0xFFFF);
    }
}
