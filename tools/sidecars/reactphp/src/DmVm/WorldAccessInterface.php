<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

interface WorldAccessInterface
{
    /**
     * @param array<string, mixed> $vars
     */
    public function spawnEntity(int $typeId, int $x, int $y, int $z, int $appearanceId = 0, int $loc = 0, array $vars = []): int;

    public function destroyEntity(int $entityId): bool;

    public function moveEntity(int $entityId, int $x, int $y, int $z, int $loc = 0): bool;

    public function getVar(int $entityId, string $name): mixed;

    public function setVar(int $entityId, string $name, mixed $value): bool;

    /**
     * @return list<int>
     */
    public function queryView(int $cx, int $cy, int $z, int $radius): array;
}
