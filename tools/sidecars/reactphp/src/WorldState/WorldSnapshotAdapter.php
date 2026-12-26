<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\WorldState;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;
use Civ13Core\Sidecars\SnapshotStore;

final class WorldSnapshotAdapter
{
    /**
     * @param array<string, mixed> $meta
     */
    public function writeBase(
        SnapshotStore $store,
        int $tick,
        int $generation,
        array $meta,
        TurfGrid $turfs,
        EntityArena $entities,
        AppearanceTable $appearances,
    ): void {
        $store->writeBase($tick, $generation, [
            SnapshotCodec::TAG_WORLD_META => json_encode($meta, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR),
            SnapshotCodec::TAG_ICONS_APP => $appearances->encode(),
            SnapshotCodec::TAG_TURF_PAGES => $turfs->encode(),
            SnapshotCodec::TAG_ENTITIES => $entities->encode(),
        ]);
    }

    /**
     * @param array<string, mixed> $meta
     */
    public function appendDirtyEpoch(
        SnapshotStore $store,
        int $epoch,
        int $tick,
        int $ledgerSeq,
        array $meta,
        TurfGrid $turfs,
        EntityArena $entities,
        AppearanceTable $appearances,
        int $sinceEpoch,
    ): void {
        $pages = [
            ['tag' => SnapshotCodec::TAG_WORLD_META, 'page_id' => 0, 'payload' => json_encode($meta, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR)],
            ['tag' => SnapshotCodec::TAG_ICONS_APP, 'page_id' => 0, 'payload' => $appearances->encode()],
        ];
        if ($turfs->dirtyChunksSince($sinceEpoch) !== []) {
            $pages[] = ['tag' => SnapshotCodec::TAG_TURF_PAGES, 'page_id' => 0, 'payload' => $turfs->encode()];
        }
        if ($entities->latchDirtyPages($sinceEpoch) !== [] || $entities->destroyedSince($sinceEpoch) !== []) {
            $pages[] = ['tag' => SnapshotCodec::TAG_ENTITIES, 'page_id' => 0, 'payload' => $entities->encode()];
        }

        $store->appendEpoch($epoch, $tick, $ledgerSeq, $pages);
    }

    /**
     * @return array{tick: int, generation: int, meta: array<string, mixed>, turfs: TurfGrid, entities: EntityArena, appearances: AppearanceTable}
     */
    public function restore(SnapshotStore $store): array
    {
        $base = $store->readBase();
        if ($base === null) {
            throw new InvalidRequestException('No base snapshot found to restore.');
        }

        $tick = $base['tick'];
        $sections = $base['sections'];

        foreach ($store->replayWal() as $epochRecord) {
            if ($epochRecord['tick'] > $tick) {
                $tick = $epochRecord['tick'];
            }
            foreach ($epochRecord['pages'] as $page) {
                $sections[$page['tag']] = $page['payload'];
            }
        }

        $meta = json_decode($sections[SnapshotCodec::TAG_WORLD_META] ?? '{}', true);
        if (!is_array($meta)) {
            throw new InvalidRequestException('Corrupt WORLD_META section in snapshot.');
        }

        return [
            'tick' => $tick,
            'generation' => $base['generation'],
            'meta' => $meta,
            'appearances' => AppearanceTable::decode($sections[SnapshotCodec::TAG_ICONS_APP] ?? '{"icons":[],"appearances":[]}'),
            'turfs' => TurfGrid::decode($sections[SnapshotCodec::TAG_TURF_PAGES] ?? ''),
            'entities' => EntityArena::decode($sections[SnapshotCodec::TAG_ENTITIES] ?? ''),
        ];
    }
}
