<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\WorldState;

use InvalidArgumentException;

final class EntityId
{
    public const INDEX_BITS = 24;
    public const INDEX_MASK = 0xFFFFFF;
    public const MAX_INDEX = 0xFFFFFF;

    public static function pack(int $index, int $gen): int
    {
        if ($index < 1 || $index > self::MAX_INDEX) {
            throw new InvalidArgumentException("Entity index out of range: {$index}");
        }
        if ($gen < 1) {
            throw new InvalidArgumentException("Entity generation must be >= 1: {$gen}");
        }

        return ($gen << self::INDEX_BITS) | $index;
    }

    public static function index(int $id): int
    {
        return $id & self::INDEX_MASK;
    }

    public static function gen(int $id): int
    {
        return $id >> self::INDEX_BITS;
    }

    public static function isValid(int $id): bool
    {
        return $id > 0 && self::index($id) >= 1 && self::gen($id) >= 1;
    }
}
