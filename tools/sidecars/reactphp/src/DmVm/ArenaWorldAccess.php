<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use Civ13Core\Sidecars\WorldState\EntityArena;

final class ArenaWorldAccess implements WorldAccessInterface
{
    public function __construct(
        public readonly EntityArena $arena,
        public int $epoch = 1,
    ) {
    }

    public function spawnEntity(int $typeId, int $x, int $y, int $z, int $appearanceId = 0, int $loc = 0, array $vars = []): int
    {
        return $this->arena->spawn($typeId, $x, $y, $z, $appearanceId, $loc, $vars, $this->epoch);
    }

    public function destroyEntity(int $entityId): bool
    {
        return $this->arena->destroy($entityId, $this->epoch);
    }

    public function moveEntity(int $entityId, int $x, int $y, int $z, int $loc = 0): bool
    {
        return $this->arena->move($entityId, $x, $y, $z, $loc, $this->epoch);
    }

    public function getVar(int $entityId, string $name): mixed
    {
        $entity = $this->arena->get($entityId);

        return $entity['vars'][$name] ?? null;
    }

    public function setVar(int $entityId, string $name, mixed $value): bool
    {
        return $this->arena->setVar($entityId, $name, $value, $this->epoch);
    }

    public function queryView(int $cx, int $cy, int $z, int $radius): array
    {
        return $this->arena->queryView($cx, $cy, $z, $radius);
    }
}
