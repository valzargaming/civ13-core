<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\WorldState;

use Civ13Core\Sidecars\InvalidRequestException;

/**
 * Paged Struct-of-Arrays (SoA) entity arena with generational IDs, integer spatial chunk index, and zero object cycles.
 */
final class EntityArena
{
    public const PAGE_SIZE = 4096;
    private const PAGE_SHIFT = 12;
    private const PAGE_MASK = self::PAGE_SIZE - 1;
    public const META_PAGE_ID = 0xFFFFFFFF;

    // Paged SoA columns indexed by [$pageId][$slot].
    /** @var array<int, array<int, int>> */
    private array $ids = [];
    /** @var array<int, array<int, int>> */
    private array $typeId = [];
    /** @var array<int, array<int, int>> */
    private array $loc = [];
    /** @var array<int, array<int, int>> */
    private array $x = [];
    /** @var array<int, array<int, int>> */
    private array $y = [];
    /** @var array<int, array<int, int>> */
    private array $z = [];
    /** @var array<int, array<int, int>> */
    private array $appearanceId = [];
    /** @var array<int, array<int, int>> */
    private array $epoch = [];
    /** @var array<int, array<int, array<string, mixed>>> */
    private array $vars = [];
    /** @var array<int, array<int, array<int, true>>> */
    private array $contents = [];

    /** @var array<int, int> Page id => last modified epoch */
    private array $pageDirtyEpochs = [];
    /** @var array<int, array<int, int>> Page id => (slot offset => last modified epoch) for compact WAL slot patches */
    private array $dirtySlotEpochs = [];
    /** @var array<int, int> Slot index (1-based) => current generation */
    private array $generations = [];
    /** @var list<int> Recycled 1-based slot indices */
    private array $freeList = [];
    private int $nextIndex = 1;

    /** @var array<int, array<int, true>> Packed integer spatial chunk key => set of live EntityIds */
    private array $spatial = [];
    /** @var array<int, int> Destroyed EntityId => epoch destroyed */
    private array $destroyedEpochs = [];

    /**
     * @param array<string, mixed> $vars
     */
    public function spawn(
        int $typeId,
        int $x,
        int $y,
        int $z,
        int $appearanceId,
        int $loc = 0,
        array $vars = [],
        int $epoch = 1,
    ): int {
        if ($this->freeList !== []) {
            $index = array_pop($this->freeList);
            $gen = $this->generations[$index];
        } else {
            $index = $this->nextIndex++;
            $gen = 1;
            $this->generations[$index] = $gen;
        }

        if ($index < 1 || $index > EntityId::MAX_INDEX) {
            $id = EntityId::pack($index, $gen);
        } else {
            $id = ($gen << EntityId::INDEX_BITS) | $index;
        }
        $zero = $index - 1;
        $pageId = $zero >> self::PAGE_SHIFT;
        $slot = $zero & self::PAGE_MASK;

        $this->ids[$pageId][$slot] = $id;
        $this->typeId[$pageId][$slot] = $typeId;
        $this->loc[$pageId][$slot] = $loc;
        $this->x[$pageId][$slot] = $x;
        $this->y[$pageId][$slot] = $y;
        $this->z[$pageId][$slot] = $z;
        $this->appearanceId[$pageId][$slot] = $appearanceId;
        $this->epoch[$pageId][$slot] = $epoch;
        $this->vars[$pageId][$slot] = $vars;
        $this->contents[$pageId][$slot] = [];
        $this->pageDirtyEpochs[$pageId] = $epoch;
        $this->dirtySlotEpochs[$pageId][$slot] = $epoch;

        $chunkKey = ($z << 32) | (((($y > 0 ? $y - 1 : 0) >> 4) & 0xFFFF) << 16) | ((($x > 0 ? $x - 1 : 0) >> 4) & 0xFFFF);
        $this->spatial[$chunkKey][$id] = true;

        if ($loc !== 0 && $this->isLive($loc)) {
            $locZero = ($loc & EntityId::INDEX_MASK) - 1;
            $locPage = $locZero >> self::PAGE_SHIFT;
            $locSlot = $locZero & self::PAGE_MASK;
            $this->contents[$locPage][$locSlot][$id] = true;
            $this->epoch[$locPage][$locSlot] = $epoch;
            $this->pageDirtyEpochs[$locPage] = $epoch;
            $this->dirtySlotEpochs[$locPage][$locSlot] = $epoch;
        }

        return $id;
    }

    /**
     * @return array{id: int, type_id: int, loc: int, x: int, y: int, z: int, appearance_id: int, epoch: int, vars: array<string, mixed>, contents: array<int, true>}|null
     */
    public function get(int $entityId): ?array
    {
        if (!$this->isLive($entityId)) {
            return null;
        }
        $zero = ($entityId & EntityId::INDEX_MASK) - 1;
        $pageId = $zero >> self::PAGE_SHIFT;
        $slot = $zero & self::PAGE_MASK;

        return [
            'id' => $this->ids[$pageId][$slot],
            'type_id' => $this->typeId[$pageId][$slot],
            'loc' => $this->loc[$pageId][$slot],
            'x' => $this->x[$pageId][$slot],
            'y' => $this->y[$pageId][$slot],
            'z' => $this->z[$pageId][$slot],
            'appearance_id' => $this->appearanceId[$pageId][$slot],
            'epoch' => $this->epoch[$pageId][$slot],
            'vars' => $this->vars[$pageId][$slot],
            'contents' => $this->contents[$pageId][$slot],
        ];
    }

    public function getVar(int $entityId, string $name): mixed
    {
        if ($entityId <= 0) {
            return null;
        }
        $index = $entityId & EntityId::INDEX_MASK;
        if ($index < 1 || ($this->generations[$index] ?? 0) !== ($entityId >> EntityId::INDEX_BITS)) {
            return null;
        }
        $zero = $index - 1;

        return $this->vars[$zero >> self::PAGE_SHIFT][$zero & self::PAGE_MASK][$name] ?? null;
    }

    /**
     * @return array{0: int, 1: int, 2: int}|null [x, y, z]
     */
    public function getCoords(int $entityId): ?array
    {
        if (!$this->isLive($entityId)) {
            return null;
        }
        $zero = ($entityId & EntityId::INDEX_MASK) - 1;
        $pageId = $zero >> self::PAGE_SHIFT;
        $slot = $zero & self::PAGE_MASK;

        return [$this->x[$pageId][$slot], $this->y[$pageId][$slot], $this->z[$pageId][$slot]];
    }

    public function getAppearanceId(int $entityId): ?int
    {
        if (!$this->isLive($entityId)) {
            return null;
        }
        $zero = ($entityId & EntityId::INDEX_MASK) - 1;

        return $this->appearanceId[$zero >> self::PAGE_SHIFT][$zero & self::PAGE_MASK];
    }

    public function getEpoch(int $entityId): ?int
    {
        if (!$this->isLive($entityId)) {
            return null;
        }
        $zero = ($entityId & EntityId::INDEX_MASK) - 1;

        return $this->epoch[$zero >> self::PAGE_SHIFT][$zero & self::PAGE_MASK];
    }

    public function move(int $entityId, int $x, int $y, int $z, int $loc = 0, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        $zero = ($entityId & EntityId::INDEX_MASK) - 1;
        $pageId = $zero >> self::PAGE_SHIFT;
        $slot = $zero & self::PAGE_MASK;

        $oldLoc = $this->loc[$pageId][$slot];
        if ($oldLoc !== $loc) {
            if ($oldLoc !== 0 && $this->isLive($oldLoc)) {
                $oldLocZero = ($oldLoc & EntityId::INDEX_MASK) - 1;
                $oldLocPage = $oldLocZero >> self::PAGE_SHIFT;
                $oldLocSlot = $oldLocZero & self::PAGE_MASK;
                unset($this->contents[$oldLocPage][$oldLocSlot][$entityId]);
                $this->epoch[$oldLocPage][$oldLocSlot] = $epoch;
                $this->pageDirtyEpochs[$oldLocPage] = $epoch;
                $this->dirtySlotEpochs[$oldLocPage][$oldLocSlot] = $epoch;
            }
            if ($loc !== 0 && $this->isLive($loc)) {
                $newLocZero = ($loc & EntityId::INDEX_MASK) - 1;
                $newLocPage = $newLocZero >> self::PAGE_SHIFT;
                $newLocSlot = $newLocZero & self::PAGE_MASK;
                $this->contents[$newLocPage][$newLocSlot][$entityId] = true;
                $this->epoch[$newLocPage][$newLocSlot] = $epoch;
                $this->pageDirtyEpochs[$newLocPage] = $epoch;
                $this->dirtySlotEpochs[$newLocPage][$newLocSlot] = $epoch;
            }
        }

        $oldX = $this->x[$pageId][$slot];
        $oldY = $this->y[$pageId][$slot];
        $oldZ = $this->z[$pageId][$slot];
        $oldKey = ($oldZ << 32) | (((($oldY > 0 ? $oldY - 1 : 0) >> 4) & 0xFFFF) << 16) | ((($oldX > 0 ? $oldX - 1 : 0) >> 4) & 0xFFFF);
        $newKey = ($z << 32) | (((($y > 0 ? $y - 1 : 0) >> 4) & 0xFFFF) << 16) | ((($x > 0 ? $x - 1 : 0) >> 4) & 0xFFFF);

        if ($oldKey !== $newKey) {
            unset($this->spatial[$oldKey][$entityId]);
            if (empty($this->spatial[$oldKey])) {
                unset($this->spatial[$oldKey]);
            }
            $this->spatial[$newKey][$entityId] = true;
        }

        $this->x[$pageId][$slot] = $x;
        $this->y[$pageId][$slot] = $y;
        $this->z[$pageId][$slot] = $z;
        $this->loc[$pageId][$slot] = $loc;
        $this->epoch[$pageId][$slot] = $epoch;
        $this->pageDirtyEpochs[$pageId] = $epoch;
        $this->dirtySlotEpochs[$pageId][$slot] = $epoch;

        return true;
    }

    public function setVar(int $entityId, string $name, mixed $value, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        $zero = ($entityId & EntityId::INDEX_MASK) - 1;
        $pageId = $zero >> self::PAGE_SHIFT;
        $slot = $zero & self::PAGE_MASK;
        $this->vars[$pageId][$slot][$name] = $value;
        $this->epoch[$pageId][$slot] = $epoch;
        $this->pageDirtyEpochs[$pageId] = $epoch;
        $this->dirtySlotEpochs[$pageId][$slot] = $epoch;

        return true;
    }

    public function setAppearance(int $entityId, int $appearanceId, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        $zero = ($entityId & EntityId::INDEX_MASK) - 1;
        $pageId = $zero >> self::PAGE_SHIFT;
        $slot = $zero & self::PAGE_MASK;
        $this->appearanceId[$pageId][$slot] = $appearanceId;
        $this->epoch[$pageId][$slot] = $epoch;
        $this->pageDirtyEpochs[$pageId] = $epoch;
        $this->dirtySlotEpochs[$pageId][$slot] = $epoch;

        return true;
    }

    public function destroy(int $entityId, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        $index = $entityId & EntityId::INDEX_MASK;
        $zero = $index - 1;
        $pageId = $zero >> self::PAGE_SHIFT;
        $slot = $zero & self::PAGE_MASK;

        $oldLoc = $this->loc[$pageId][$slot];
        if ($oldLoc !== 0 && $this->isLive($oldLoc)) {
            $locZero = ($oldLoc & EntityId::INDEX_MASK) - 1;
            $locPage = $locZero >> self::PAGE_SHIFT;
            $locSlot = $locZero & self::PAGE_MASK;
            unset($this->contents[$locPage][$locSlot][$entityId]);
            $this->epoch[$locPage][$locSlot] = $epoch;
            $this->pageDirtyEpochs[$locPage] = $epoch;
            $this->dirtySlotEpochs[$locPage][$locSlot] = $epoch;
        }

        foreach ($this->contents[$pageId][$slot] as $childId => $_) {
            if ($this->isLive($childId)) {
                $childZero = ($childId & EntityId::INDEX_MASK) - 1;
                $childPage = $childZero >> self::PAGE_SHIFT;
                $childSlot = $childZero & self::PAGE_MASK;
                $this->loc[$childPage][$childSlot] = 0;
                $this->epoch[$childPage][$childSlot] = $epoch;
                $this->pageDirtyEpochs[$childPage] = $epoch;
                $this->dirtySlotEpochs[$childPage][$childSlot] = $epoch;
            }
        }

        $oldKey = self::chunkKey($this->x[$pageId][$slot], $this->y[$pageId][$slot], $this->z[$pageId][$slot]);
        unset($this->spatial[$oldKey][$entityId]);
        if (empty($this->spatial[$oldKey])) {
            unset($this->spatial[$oldKey]);
        }

        unset(
            $this->ids[$pageId][$slot],
            $this->typeId[$pageId][$slot],
            $this->loc[$pageId][$slot],
            $this->x[$pageId][$slot],
            $this->y[$pageId][$slot],
            $this->z[$pageId][$slot],
            $this->appearanceId[$pageId][$slot],
            $this->epoch[$pageId][$slot],
            $this->vars[$pageId][$slot],
            $this->contents[$pageId][$slot],
        );
        $this->pageDirtyEpochs[$pageId] = $epoch;
        $this->dirtySlotEpochs[$pageId][$slot] = $epoch;

        $this->generations[$index]++;
        $this->freeList[] = $index;
        $this->destroyedEpochs[$entityId] = $epoch;

        return true;
    }

    /**
     * @return list<int> Live EntityIds within [cx - radius, cx + radius] x [cy - radius, cy + radius] on z-level $z.
     */
    public function queryView(int $cx, int $cy, int $z, int $radius): array
    {
        $minX = $cx - $radius;
        $maxX = $cx + $radius;
        $minY = $cy - $radius;
        $maxY = $cy + $radius;

        $cMinX = ($minX > 0 ? $minX - 1 : 0) >> 4;
        $cMaxX = ($maxX > 0 ? $maxX - 1 : 0) >> 4;
        $cMinY = ($minY > 0 ? $minY - 1 : 0) >> 4;
        $cMaxY = ($maxY > 0 ? $maxY - 1 : 0) >> 4;

        $zBase = $z << 32;
        $found = [];
        for ($chY = $cMinY; $chY <= $cMaxY; $chY++) {
            $rowBase = $zBase | (($chY & 0xFFFF) << 16);
            for ($chX = $cMinX; $chX <= $cMaxX; $chX++) {
                $bucket = $this->spatial[$rowBase | ($chX & 0xFFFF)] ?? null;
                if ($bucket === null) {
                    continue;
                }
                foreach ($bucket as $id => $_) {
                    $zero = ($id & EntityId::INDEX_MASK) - 1;
                    $pid = $zero >> self::PAGE_SHIFT;
                    $slot = $zero & self::PAGE_MASK;
                    $ex = $this->x[$pid][$slot] ?? null;
                    if ($ex === null) {
                        continue;
                    }
                    $ey = $this->y[$pid][$slot];
                    if ($ex >= $minX && $ex <= $maxX && $ey >= $minY && $ey <= $maxY) {
                        $found[] = $id;
                    }
                }
            }
        }
        sort($found, SORT_NUMERIC);

        return $found;
    }

    /**
     * Single-pass spatial view query returning ActivityFrameBuilder entity cells with zero get() array allocations.
     *
     * @return list<array{0: int, 1: int, 2: int, 3: int, 4: int}>
     */
    public function queryViewRenderCells(int $cx, int $cy, int $z, int $radius, int $sinceEpoch, bool $includeAll): array
    {
        $minX = $cx - $radius;
        $maxX = $cx + $radius;
        $minY = $cy - $radius;
        $maxY = $cy + $radius;

        $cMinX = ($minX > 0 ? $minX - 1 : 0) >> 4;
        $cMaxX = ($maxX > 0 ? $maxX - 1 : 0) >> 4;
        $cMinY = ($minY > 0 ? $minY - 1 : 0) >> 4;
        $cMaxY = ($maxY > 0 ? $maxY - 1 : 0) >> 4;

        $zBase = $z << 32;
        $byId = [];
        for ($chY = $cMinY; $chY <= $cMaxY; $chY++) {
            $rowBase = $zBase | (($chY & 0xFFFF) << 16);
            for ($chX = $cMinX; $chX <= $cMaxX; $chX++) {
                $bucket = $this->spatial[$rowBase | ($chX & 0xFFFF)] ?? null;
                if ($bucket === null) {
                    continue;
                }
                foreach ($bucket as $id => $_) {
                    $zero = ($id & EntityId::INDEX_MASK) - 1;
                    $pid = $zero >> self::PAGE_SHIFT;
                    $slot = $zero & self::PAGE_MASK;
                    $ex = $this->x[$pid][$slot] ?? null;
                    if ($ex === null) {
                        continue;
                    }
                    $ey = $this->y[$pid][$slot];
                    if ($ex < $minX || $ex > $maxX || $ey < $minY || $ey > $maxY) {
                        continue;
                    }
                    if (!$includeAll && $this->epoch[$pid][$slot] <= $sinceEpoch) {
                        continue;
                    }
                    $byId[$id] = [$ex, $ey, 1, $this->appearanceId[$pid][$slot], $id];
                }
            }
        }
        if ($byId === []) {
            return [];
        }
        ksort($byId, SORT_NUMERIC);

        return array_values($byId);
    }

    /**
     * Returns page arrays modified strictly after $sinceEpoch.
     *
     * @return array<int, array<int, array{id: int, type_id: int, loc: int, x: int, y: int, z: int, appearance_id: int, epoch: int, vars: array<string, mixed>, contents: array<int, true>}>>
     */
    public function latchDirtyPages(int $sinceEpoch): array
    {
        $dirty = [];
        foreach ($this->pageDirtyEpochs as $pageId => $epoch) {
            if ($epoch > $sinceEpoch) {
                $dirty[$pageId] = $this->materializePage($pageId);
            }
        }

        return $dirty;
    }

    /**
     * @return list<array{page_id: int, payload: string}> Incremental WAL page patches + meta patch when dirty.
     */
    public function dirtyPagePatchesSince(int $sinceEpoch): array
    {
        $patches = [];
        foreach ($this->pageDirtyEpochs as $pageId => $epoch) {
            if ($epoch <= $sinceEpoch) {
                continue;
            }
            $patches[] = [
                'page_id' => $pageId + 1,
                'payload' => $this->encodePagePatch($pageId, $sinceEpoch),
            ];
        }
        if ($patches !== [] || $this->destroyedSince($sinceEpoch) !== []) {
            $patches[] = [
                'page_id' => self::META_PAGE_ID,
                'payload' => $this->encodeMetaPatch(),
            ];
        }

        return $patches;
    }

    public function encodePagePatch(int $pageId, int $sinceEpoch = 0): string
    {
        $gens = [];
        $slots = [];
        $deleted = [];
        $baseIndex = ($pageId << self::PAGE_SHIFT) + 1;

        if ($sinceEpoch > 0 && isset($this->dirtySlotEpochs[$pageId])) {
            foreach ($this->dirtySlotEpochs[$pageId] as $slot => $slotEpoch) {
                if ($slotEpoch <= $sinceEpoch) {
                    continue;
                }
                $index = $baseIndex + $slot;
                if (isset($this->generations[$index])) {
                    $gens[$index] = $this->generations[$index];
                }
                if (isset($this->ids[$pageId][$slot])) {
                    $slots[$slot] = [
                        'id' => $this->ids[$pageId][$slot],
                        'type_id' => $this->typeId[$pageId][$slot],
                        'loc' => $this->loc[$pageId][$slot],
                        'x' => $this->x[$pageId][$slot],
                        'y' => $this->y[$pageId][$slot],
                        'z' => $this->z[$pageId][$slot],
                        'appearance_id' => $this->appearanceId[$pageId][$slot],
                        'epoch' => $this->epoch[$pageId][$slot],
                        'vars' => $this->vars[$pageId][$slot],
                        'contents' => array_keys($this->contents[$pageId][$slot]),
                    ];
                } else {
                    $deleted[] = $slot;
                }
            }

            return json_encode([
                'mode' => 'delta',
                'page_id' => $pageId,
                'gens' => $gens,
                'slots' => $slots,
                'deleted' => $deleted,
            ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
        }

        $maxIndex = min($this->nextIndex - 1, $baseIndex + self::PAGE_SIZE - 1);
        for ($index = $baseIndex; $index <= $maxIndex; $index++) {
            if (isset($this->generations[$index])) {
                $gens[$index] = $this->generations[$index];
            }
        }

        if (isset($this->ids[$pageId])) {
            foreach ($this->ids[$pageId] as $slot => $id) {
                $slots[$slot] = [
                    'id' => $id,
                    'type_id' => $this->typeId[$pageId][$slot],
                    'loc' => $this->loc[$pageId][$slot],
                    'x' => $this->x[$pageId][$slot],
                    'y' => $this->y[$pageId][$slot],
                    'z' => $this->z[$pageId][$slot],
                    'appearance_id' => $this->appearanceId[$pageId][$slot],
                    'epoch' => $this->epoch[$pageId][$slot],
                    'vars' => $this->vars[$pageId][$slot],
                    'contents' => array_keys($this->contents[$pageId][$slot]),
                ];
            }
        }

        return json_encode([
            'mode' => 'full',
            'page_id' => $pageId,
            'gens' => $gens,
            'slots' => $slots,
        ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    public function encodeMetaPatch(): string
    {
        return json_encode([
            'next_index' => $this->nextIndex,
            'free_list' => $this->freeList,
        ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    public function applyPagePatch(int $pageId, string $payload): void
    {
        $data = json_decode($payload, true);
        if (!is_array($data) || !isset($data['slots']) || !is_array($data['slots'])) {
            throw new InvalidRequestException('Invalid EntityArena page patch payload.');
        }

        $isDelta = ($data['mode'] ?? 'full') === 'delta';
        if ($isDelta) {
            $touched = array_map('intval', array_keys($data['slots']));
            if (isset($data['deleted']) && is_array($data['deleted'])) {
                foreach ($data['deleted'] as $delSlot) {
                    $touched[] = (int) $delSlot;
                }
            }
            foreach ($touched as $slot) {
                if (isset($this->ids[$pageId][$slot])) {
                    $oldId = $this->ids[$pageId][$slot];
                    $oldKey = self::chunkKey($this->x[$pageId][$slot], $this->y[$pageId][$slot], $this->z[$pageId][$slot]);
                    unset($this->spatial[$oldKey][$oldId]);
                    if (empty($this->spatial[$oldKey])) {
                        unset($this->spatial[$oldKey]);
                    }
                    unset(
                        $this->ids[$pageId][$slot],
                        $this->typeId[$pageId][$slot],
                        $this->loc[$pageId][$slot],
                        $this->x[$pageId][$slot],
                        $this->y[$pageId][$slot],
                        $this->z[$pageId][$slot],
                        $this->appearanceId[$pageId][$slot],
                        $this->epoch[$pageId][$slot],
                        $this->vars[$pageId][$slot],
                        $this->contents[$pageId][$slot],
                    );
                }
            }
        } else {
            // Remove old live entities on this page from spatial index before replacing page columns.
            if (isset($this->ids[$pageId])) {
                foreach ($this->ids[$pageId] as $slot => $oldId) {
                    $oldKey = self::chunkKey($this->x[$pageId][$slot], $this->y[$pageId][$slot], $this->z[$pageId][$slot]);
                    unset($this->spatial[$oldKey][$oldId]);
                    if (empty($this->spatial[$oldKey])) {
                        unset($this->spatial[$oldKey]);
                    }
                }
            }

            unset(
                $this->ids[$pageId],
                $this->typeId[$pageId],
                $this->loc[$pageId],
                $this->x[$pageId],
                $this->y[$pageId],
                $this->z[$pageId],
                $this->appearanceId[$pageId],
                $this->epoch[$pageId],
                $this->vars[$pageId],
                $this->contents[$pageId],
            );
        }

        if (isset($data['gens']) && is_array($data['gens'])) {
            foreach ($data['gens'] as $idx => $gen) {
                $this->generations[(int) $idx] = (int) $gen;
            }
        }

        foreach ($data['slots'] as $slotKey => $record) {
            if (!is_array($record)) {
                throw new InvalidRequestException('Invalid EntityArena slot in page patch.');
            }
            $slot = (int) $slotKey;
            $id = (int) $record['id'];
            $x = (int) $record['x'];
            $y = (int) $record['y'];
            $z = (int) $record['z'];
            $contents = [];
            foreach ($record['contents'] ?? [] as $cid) {
                $contents[(int) $cid] = true;
            }

            $this->ids[$pageId][$slot] = $id;
            $this->typeId[$pageId][$slot] = (int) $record['type_id'];
            $this->loc[$pageId][$slot] = (int) $record['loc'];
            $this->x[$pageId][$slot] = $x;
            $this->y[$pageId][$slot] = $y;
            $this->z[$pageId][$slot] = $z;
            $this->appearanceId[$pageId][$slot] = (int) $record['appearance_id'];
            $this->epoch[$pageId][$slot] = (int) ($record['epoch'] ?? 0);
            $this->vars[$pageId][$slot] = is_array($record['vars'] ?? null) ? $record['vars'] : [];
            $this->contents[$pageId][$slot] = $contents;

            $this->spatial[self::chunkKey($x, $y, $z)][$id] = true;
        }
    }

    public function applyMetaPatch(string $payload): void
    {
        $data = json_decode($payload, true);
        if (!is_array($data) || !isset($data['next_index'], $data['free_list']) || !is_array($data['free_list'])) {
            throw new InvalidRequestException('Invalid EntityArena meta patch payload.');
        }
        $this->nextIndex = (int) $data['next_index'];
        $this->freeList = array_map('intval', $data['free_list']);
    }

    /**
     * @return list<int>
     */
    public function destroyedSince(int $sinceEpoch): array
    {
        $gone = [];
        foreach ($this->destroyedEpochs as $id => $epoch) {
            if ($epoch > $sinceEpoch) {
                $gone[] = $id;
            }
        }
        sort($gone, SORT_NUMERIC);

        return $gone;
    }

    /**
     * Prunes destroyed-entity tombstones recorded at or before $epoch to bound memory growth.
     */
    public function pruneDestroyedUpTo(int $epoch): int
    {
        $pruned = 0;
        foreach ($this->destroyedEpochs as $id => $destroyedAt) {
            if ($destroyedAt <= $epoch) {
                unset($this->destroyedEpochs[$id]);
                $pruned++;
            }
        }

        return $pruned;
    }

    public function encode(): string
    {
        $encodedPages = [];
        foreach ($this->ids as $pageId => $slotIds) {
            $encodedSlots = [];
            foreach ($slotIds as $slot => $id) {
                $encodedSlots[$slot] = [
                    'id' => $id,
                    'type_id' => $this->typeId[$pageId][$slot],
                    'loc' => $this->loc[$pageId][$slot],
                    'x' => $this->x[$pageId][$slot],
                    'y' => $this->y[$pageId][$slot],
                    'z' => $this->z[$pageId][$slot],
                    'appearance_id' => $this->appearanceId[$pageId][$slot],
                    'epoch' => $this->epoch[$pageId][$slot],
                    'vars' => $this->vars[$pageId][$slot],
                    'contents' => array_keys($this->contents[$pageId][$slot]),
                ];
            }
            $encodedPages[$pageId] = $encodedSlots;
        }

        return json_encode([
            'next_index' => $this->nextIndex,
            'generations' => $this->generations,
            'free_list' => $this->freeList,
            'pages' => $encodedPages,
        ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    public static function decode(string $bytes): self
    {
        $data = json_decode($bytes, true);
        if (!is_array($data) || !isset($data['next_index'], $data['generations'], $data['free_list'], $data['pages'])) {
            throw new InvalidRequestException('Invalid EntityArena payload.');
        }

        $arena = new self();
        $arena->nextIndex = (int) $data['next_index'];
        $arena->generations = [];
        foreach ($data['generations'] as $idx => $gen) {
            $arena->generations[(int) $idx] = (int) $gen;
        }
        $arena->freeList = array_map('intval', $data['free_list']);

        foreach ($data['pages'] as $pageId => $slots) {
            $pid = (int) $pageId;
            foreach ($slots as $slot => $record) {
                $s = (int) $slot;
                $id = (int) $record['id'];
                $x = (int) $record['x'];
                $y = (int) $record['y'];
                $z = (int) $record['z'];
                $contents = [];
                foreach ($record['contents'] ?? [] as $cid) {
                    $contents[(int) $cid] = true;
                }
                $arena->ids[$pid][$s] = $id;
                $arena->typeId[$pid][$s] = (int) $record['type_id'];
                $arena->loc[$pid][$s] = (int) $record['loc'];
                $arena->x[$pid][$s] = $x;
                $arena->y[$pid][$s] = $y;
                $arena->z[$pid][$s] = $z;
                $arena->appearanceId[$pid][$s] = (int) $record['appearance_id'];
                $arena->epoch[$pid][$s] = (int) ($record['epoch'] ?? 0);
                $arena->vars[$pid][$s] = is_array($record['vars'] ?? null) ? $record['vars'] : [];
                $arena->contents[$pid][$s] = $contents;
                $arena->spatial[self::chunkKey($x, $y, $z)][$id] = true;
            }
        }

        return $arena;
    }

    /**
     * @return array<int, array{id: int, type_id: int, loc: int, x: int, y: int, z: int, appearance_id: int, epoch: int, vars: array<string, mixed>, contents: array<int, true>}>
     */
    private function materializePage(int $pageId): array
    {
        $out = [];
        if (!isset($this->ids[$pageId])) {
            return $out;
        }
        foreach ($this->ids[$pageId] as $slot => $id) {
            $out[$slot] = [
                'id' => $id,
                'type_id' => $this->typeId[$pageId][$slot],
                'loc' => $this->loc[$pageId][$slot],
                'x' => $this->x[$pageId][$slot],
                'y' => $this->y[$pageId][$slot],
                'z' => $this->z[$pageId][$slot],
                'appearance_id' => $this->appearanceId[$pageId][$slot],
                'epoch' => $this->epoch[$pageId][$slot],
                'vars' => $this->vars[$pageId][$slot],
                'contents' => $this->contents[$pageId][$slot],
            ];
        }

        return $out;
    }

    private function isLive(int $entityId): bool
    {
        if ($entityId <= 0) {
            return false;
        }
        $index = $entityId & EntityId::INDEX_MASK;
        if ($index < 1 || ($this->generations[$index] ?? 0) !== ($entityId >> EntityId::INDEX_BITS)) {
            return false;
        }
        $zero = $index - 1;

        return isset($this->ids[$zero >> self::PAGE_SHIFT][$zero & self::PAGE_MASK]);
    }

    private static function chunkKey(int $x, int $y, int $z): int
    {
        $cx = ($x > 0 ? $x - 1 : 0) >> 4;
        $cy = ($y > 0 ? $y - 1 : 0) >> 4;

        return ($z << 32) | (($cy & 0xFFFF) << 16) | ($cx & 0xFFFF);
    }
}
