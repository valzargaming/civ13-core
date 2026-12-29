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
        $includeAll = $reset || $moved;
        if ($minX <= $maxX && $minY <= $maxY) {
            $cMinX = ($minX - 1) >> 4;
            $cMaxX = ($maxX - 1) >> 4;
            $cMinY = ($minY - 1) >> 4;
            $cMaxY = ($maxY - 1) >> 4;
            $zBase = $z << 32;

            for ($chY = $cMinY; $chY <= $cMaxY; $chY++) {
                $rowKeyBase = $zBase | (($chY & 0xFFFF) << 16);
                $chunkMinY = max($minY, ($chY << 4) + 1);
                $chunkMaxY = min($maxY, ($chY << 4) + TurfGrid::CHUNK_SIZE);

                for ($chX = $cMinX; $chX <= $cMaxX; $chX++) {
                    if (!$includeAll && $turfs->chunkDirtyEpochByIntKey($rowKeyBase | ($chX & 0xFFFF)) <= $sinceEpoch) {
                        continue;
                    }
                    $chunkMinX = max($minX, ($chX << 4) + 1);
                    $chunkMaxX = min($maxX, ($chX << 4) + TurfGrid::CHUNK_SIZE);

                    for ($y = $chunkMinY; $y <= $chunkMaxY; $y++) {
                        for ($x = $chunkMinX; $x <= $chunkMaxX; $x++) {
                            $cells[] = [$x, $y, 0, $turfs->getTurfAppearance($x, $y, $z), 0];
                        }
                    }
                }
            }
        }

        foreach ($entities->queryViewRenderCells($cx, $cy, $z, $radius, $sinceEpoch, $includeAll) as $cell) {
            $cells[] = $cell;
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
