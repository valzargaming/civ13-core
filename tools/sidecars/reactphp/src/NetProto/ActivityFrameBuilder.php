<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\NetProto;

use Civ13Core\Sidecars\WorldState\AppearanceTable;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\TurfGrid;

/**
 * Stateful per-viewer Discord Activity delta frame builder matching scene.js contracts.
 */
final class ActivityFrameBuilder
{
    private int $lastEpoch = 0;
    private int $lastIconId = 0;
    private int $lastAppearanceId = 0;
    private ?int $lastCx = null;
    private ?int $lastCy = null;
    private ?int $lastZ = null;
    private ?int $lastRadius = null;
    private bool $hasSentBase = false;

    /**
     * @return array<string, mixed>
     */
    public function buildFrame(
        TurfGrid $turfs,
        EntityArena $entities,
        AppearanceTable $appearances,
        int $cx,
        int $cy,
        int $z,
        int $radius,
        int $currentEpoch,
        bool $forceReset = false,
    ): array {
        $moved = ($this->lastCx !== $cx || $this->lastCy !== $cy || $this->lastZ !== $z || $this->lastRadius !== $radius);
        $reset = !$this->hasSentBase || $forceReset;
        $sinceEpoch = $reset ? 0 : $this->lastEpoch;

        $icons = $reset ? $appearances->iconsSince(0) : $appearances->iconsSince($this->lastIconId);
        $apps = $reset ? $appearances->appearancesSince(0) : $appearances->appearancesSince($this->lastAppearanceId);

        $minX = max(1, $cx - $radius);
        $maxX = min($turfs->maxX(), $cx + $radius);
        $minY = max(1, $cy - $radius);
        $maxY = min($turfs->maxY(), $cy + $radius);

        $cells = [];
        for ($y = $minY; $y <= $maxY; $y++) {
            for ($x = $minX; $x <= $maxX; $x++) {
                $chunkKey = sprintf('%d:%d:%d', $z, intdiv($x - 1, TurfGrid::CHUNK_SIZE), intdiv($y - 1, TurfGrid::CHUNK_SIZE));
                if (!$reset && !$moved && $turfs->chunkDirtyEpoch($chunkKey) <= $sinceEpoch) {
                    continue;
                }
                $turf = $turfs->getTurf($x, $y, $z);
                $cells[] = [$x, $y, 0, $turf['appearance_id'], 0];
            }
        }

        foreach ($entities->queryView($cx, $cy, $z, $radius) as $entityId) {
            $entity = $entities->get($entityId);
            if ($entity === null) {
                continue;
            }
            if (!$reset && !$moved && $entity['epoch'] <= $sinceEpoch) {
                continue;
            }
            $cells[] = [$entity['x'], $entity['y'], 1, $entity['appearance_id'], $entity['id']];
        }

        $gone = $reset ? [] : $entities->destroyedSince($sinceEpoch);

        $this->hasSentBase = true;
        $this->lastEpoch = $currentEpoch;
        $this->lastIconId = $appearances->iconCount();
        $this->lastAppearanceId = $appearances->appearanceCount();
        $this->lastCx = $cx;
        $this->lastCy = $cy;
        $this->lastZ = $z;
        $this->lastRadius = $radius;

        return [
            'reset' => $reset ? 1 : 0,
            'delta' => $reset ? 0 : 1,
            'flat' => 1,
            'region' => [$minX, $minY, $maxX, $maxY, $z],
            'center' => [$cx, $cy],
            'icons' => $icons,
            'appearances' => $apps,
            'cells' => $cells,
            'gone' => $gone,
        ];
    }
}
