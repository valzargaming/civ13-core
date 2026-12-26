<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\WorldState;

use Civ13Core\Sidecars\InvalidRequestException;

/**
 * Flat integer-indexed entity arena with generational IDs, spatial chunk index, and zero object cycles.
 */
final class EntityArena
{
    public const PAGE_SIZE = 4096;

    /** @var array<int, array<int, array{id: int, type_id: int, loc: int, x: int, y: int, z: int, appearance_id: int, epoch: int, vars: array<string, mixed>, contents: array<int, true>}>> */
    private array $pages = [];
    /** @var array<int, int> Page id => last modified epoch */
    private array $pageDirtyEpochs = [];
    /** @var array<int, int> Slot index (1-based) => current generation */
    private array $generations = [];
    /** @var list<int> Recycled 1-based slot indices */
    private array $freeList = [];
    private int $nextIndex = 1;

    /** @var array<string, array<int, true>> Spatial chunk key "z:cx:cy" => set of live EntityIds */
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

        $id = EntityId::pack($index, $gen);
        [$pageId, $slot] = self::slotOf($index);

        $this->pages[$pageId][$slot] = [
            'id' => $id,
            'type_id' => $typeId,
            'loc' => $loc,
            'x' => $x,
            'y' => $y,
            'z' => $z,
            'appearance_id' => $appearanceId,
            'epoch' => $epoch,
            'vars' => $vars,
            'contents' => [],
        ];
        $this->pageDirtyEpochs[$pageId] = $epoch;
        $this->addSpatial($id, $x, $y, $z);

        if ($loc !== 0 && $this->isLive($loc)) {
            [$locPage, $locSlot] = self::slotOf(EntityId::index($loc));
            $this->pages[$locPage][$locSlot]['contents'][$id] = true;
            $this->pages[$locPage][$locSlot]['epoch'] = $epoch;
            $this->pageDirtyEpochs[$locPage] = $epoch;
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
        [$pageId, $slot] = self::slotOf(EntityId::index($entityId));

        return $this->pages[$pageId][$slot];
    }

    public function move(int $entityId, int $x, int $y, int $z, int $loc = 0, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        [$pageId, $slot] = self::slotOf(EntityId::index($entityId));
        $old = $this->pages[$pageId][$slot];

        if ($old['loc'] !== $loc) {
            if ($old['loc'] !== 0 && $this->isLive($old['loc'])) {
                [$oldLocPage, $oldLocSlot] = self::slotOf(EntityId::index($old['loc']));
                unset($this->pages[$oldLocPage][$oldLocSlot]['contents'][$entityId]);
                $this->pages[$oldLocPage][$oldLocSlot]['epoch'] = $epoch;
                $this->pageDirtyEpochs[$oldLocPage] = $epoch;
            }
            if ($loc !== 0 && $this->isLive($loc)) {
                [$newLocPage, $newLocSlot] = self::slotOf(EntityId::index($loc));
                $this->pages[$newLocPage][$newLocSlot]['contents'][$entityId] = true;
                $this->pages[$newLocPage][$newLocSlot]['epoch'] = $epoch;
                $this->pageDirtyEpochs[$newLocPage] = $epoch;
            }
        }

        $this->removeSpatial($entityId, $old['x'], $old['y'], $old['z']);
        $this->addSpatial($entityId, $x, $y, $z);

        $this->pages[$pageId][$slot]['x'] = $x;
        $this->pages[$pageId][$slot]['y'] = $y;
        $this->pages[$pageId][$slot]['z'] = $z;
        $this->pages[$pageId][$slot]['loc'] = $loc;
        $this->pages[$pageId][$slot]['epoch'] = $epoch;
        $this->pageDirtyEpochs[$pageId] = $epoch;

        return true;
    }

    public function setVar(int $entityId, string $name, mixed $value, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        [$pageId, $slot] = self::slotOf(EntityId::index($entityId));
        $this->pages[$pageId][$slot]['vars'][$name] = $value;
        $this->pages[$pageId][$slot]['epoch'] = $epoch;
        $this->pageDirtyEpochs[$pageId] = $epoch;

        return true;
    }

    public function setAppearance(int $entityId, int $appearanceId, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        [$pageId, $slot] = self::slotOf(EntityId::index($entityId));
        $this->pages[$pageId][$slot]['appearance_id'] = $appearanceId;
        $this->pages[$pageId][$slot]['epoch'] = $epoch;
        $this->pageDirtyEpochs[$pageId] = $epoch;

        return true;
    }

    public function destroy(int $entityId, int $epoch = 1): bool
    {
        if (!$this->isLive($entityId)) {
            return false;
        }
        $index = EntityId::index($entityId);
        [$pageId, $slot] = self::slotOf($index);
        $record = $this->pages[$pageId][$slot];

        if ($record['loc'] !== 0 && $this->isLive($record['loc'])) {
            [$locPage, $locSlot] = self::slotOf(EntityId::index($record['loc']));
            unset($this->pages[$locPage][$locSlot]['contents'][$entityId]);
            $this->pages[$locPage][$locSlot]['epoch'] = $epoch;
            $this->pageDirtyEpochs[$locPage] = $epoch;
        }

        foreach (array_keys($record['contents']) as $childId) {
            if ($this->isLive($childId)) {
                [$childPage, $childSlot] = self::slotOf(EntityId::index($childId));
                $this->pages[$childPage][$childSlot]['loc'] = 0;
                $this->pages[$childPage][$childSlot]['epoch'] = $epoch;
                $this->pageDirtyEpochs[$childPage] = $epoch;
            }
        }

        $this->removeSpatial($entityId, $record['x'], $record['y'], $record['z']);
        unset($this->pages[$pageId][$slot]);
        $this->pageDirtyEpochs[$pageId] = $epoch;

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

        $cMinX = intdiv(max(0, $minX - 1), TurfGrid::CHUNK_SIZE);
        $cMaxX = intdiv(max(0, $maxX - 1), TurfGrid::CHUNK_SIZE);
        $cMinY = intdiv(max(0, $minY - 1), TurfGrid::CHUNK_SIZE);
        $cMaxY = intdiv(max(0, $maxY - 1), TurfGrid::CHUNK_SIZE);

        $found = [];
        for ($chY = $cMinY; $chY <= $cMaxY; $chY++) {
            for ($chX = $cMinX; $chX <= $cMaxX; $chX++) {
                $bucket = $this->spatial["{$z}:{$chX}:{$chY}"] ?? null;
                if ($bucket === null) {
                    continue;
                }
                foreach (array_keys($bucket) as $id) {
                    $entity = $this->get($id);
                    if ($entity === null) {
                        continue;
                    }
                    if ($entity['x'] >= $minX && $entity['x'] <= $maxX && $entity['y'] >= $minY && $entity['y'] <= $maxY) {
                        $found[] = $id;
                    }
                }
            }
        }
        sort($found, SORT_NUMERIC);

        return $found;
    }

    /**
     * O(1) Zend CoW latch of page arrays modified strictly after $sinceEpoch.
     *
     * @return array<int, array<int, array{id: int, type_id: int, loc: int, x: int, y: int, z: int, appearance_id: int, epoch: int, vars: array<string, mixed>, contents: array<int, true>}>>
     */
    public function latchDirtyPages(int $sinceEpoch): array
    {
        $dirty = [];
        foreach ($this->pageDirtyEpochs as $pageId => $epoch) {
            if ($epoch > $sinceEpoch) {
                $dirty[$pageId] = $this->pages[$pageId] ?? [];
            }
        }

        return $dirty;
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

    public function encode(): string
    {
        $encodedPages = [];
        foreach ($this->pages as $pageId => $slots) {
            $encodedSlots = [];
            foreach ($slots as $slot => $record) {
                $record['contents'] = array_keys($record['contents']);
                $encodedSlots[$slot] = $record;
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
        $arena->pages = [];
        $arena->spatial = [];

        foreach ($data['pages'] as $pageId => $slots) {
            $pid = (int) $pageId;
            $arena->pages[$pid] = [];
            foreach ($slots as $slot => $record) {
                $contents = [];
                foreach ($record['contents'] ?? [] as $cid) {
                    $contents[(int) $cid] = true;
                }
                $entry = [
                    'id' => (int) $record['id'],
                    'type_id' => (int) $record['type_id'],
                    'loc' => (int) $record['loc'],
                    'x' => (int) $record['x'],
                    'y' => (int) $record['y'],
                    'z' => (int) $record['z'],
                    'appearance_id' => (int) $record['appearance_id'],
                    'epoch' => (int) ($record['epoch'] ?? 0),
                    'vars' => is_array($record['vars'] ?? null) ? $record['vars'] : [],
                    'contents' => $contents,
                ];
                $arena->pages[$pid][(int) $slot] = $entry;
                $arena->addSpatial($entry['id'], $entry['x'], $entry['y'], $entry['z']);
            }
        }

        return $arena;
    }

    private function isLive(int $entityId): bool
    {
        if (!EntityId::isValid($entityId)) {
            return false;
        }
        $index = EntityId::index($entityId);
        if (($this->generations[$index] ?? 0) !== EntityId::gen($entityId)) {
            return false;
        }
        [$pageId, $slot] = self::slotOf($index);

        return isset($this->pages[$pageId][$slot]);
    }

    /**
     * @return array{0: int, 1: int}
     */
    private static function slotOf(int $index): array
    {
        $zero = $index - 1;

        return [intdiv($zero, self::PAGE_SIZE), $zero % self::PAGE_SIZE];
    }

    private function addSpatial(int $id, int $x, int $y, int $z): void
    {
        $key = self::chunkKey($x, $y, $z);
        $this->spatial[$key][$id] = true;
    }

    private function removeSpatial(int $id, int $x, int $y, int $z): void
    {
        $key = self::chunkKey($x, $y, $z);
        unset($this->spatial[$key][$id]);
        if (empty($this->spatial[$key])) {
            unset($this->spatial[$key]);
        }
    }

    private static function chunkKey(int $x, int $y, int $z): string
    {
        $cx = intdiv(max(0, $x - 1), TurfGrid::CHUNK_SIZE);
        $cy = intdiv(max(0, $y - 1), TurfGrid::CHUNK_SIZE);

        return "{$z}:{$cx}:{$cy}";
    }
}
