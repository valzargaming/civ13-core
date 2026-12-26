<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\SnapshotCodec;
use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\WorldState\AppearanceTable;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\TurfGrid;

/**
 * Full 10-section C13SNAP adapter capturing and restoring both WorldState and live DmVm state.
 */
final class FullSnapshotAdapter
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
        DmVm $vm,
    ): void {
        $sections = [
            SnapshotCodec::TAG_WORLD_META => json_encode($meta, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR),
            SnapshotCodec::TAG_ICONS_APP => $appearances->encode(),
            SnapshotCodec::TAG_TURF_PAGES => $turfs->encode(),
            SnapshotCodec::TAG_ENTITIES => $entities->encode(),
        ] + $vm->exportSections();

        $store->writeBase($tick, $generation, $sections);
    }

    /**
     * @return array{
     *   tick: int,
     *   generation: int,
     *   meta: array<string, mixed>,
     *   turfs: TurfGrid,
     *   entities: EntityArena,
     *   appearances: AppearanceTable,
     *   world: ArenaWorldAccess,
     *   effects: RecordingHostEffects,
     *   vm: DmVm
     * }
     */
    public function restore(SnapshotStore $store): array
    {
        $base = $store->readBase();
        if ($base === null) {
            throw new InvalidRequestException('No base snapshot found to restore.');
        }

        $sections = $base['sections'];
        $tick = $base['tick'];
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
            throw new InvalidRequestException('Corrupt WORLD_META section.');
        }

        $appearances = AppearanceTable::decode($sections[SnapshotCodec::TAG_ICONS_APP] ?? '{"icons":[],"appearances":[]}');
        $turfs = TurfGrid::decode($sections[SnapshotCodec::TAG_TURF_PAGES] ?? '');
        $entities = EntityArena::decode($sections[SnapshotCodec::TAG_ENTITIES] ?? '');
        $world = new ArenaWorldAccess($entities, $tick + 1);
        $effects = new RecordingHostEffects();
        $vm = new DmVm($world, $effects);
        $vm->importSections($sections);

        return [
            'tick' => $tick,
            'generation' => $base['generation'],
            'meta' => $meta,
            'turfs' => $turfs,
            'entities' => $entities,
            'appearances' => $appearances,
            'world' => $world,
            'effects' => $effects,
            'vm' => $vm,
        ];
    }

    /**
     * Restores a live-playtest clone snapshot, deterministically stubbing pending external HTTP effects.
     *
     * @return array{
     *   tick: int,
     *   generation: int,
     *   meta: array<string, mixed>,
     *   turfs: TurfGrid,
     *   entities: EntityArena,
     *   appearances: AppearanceTable,
     *   world: ArenaWorldAccess,
     *   effects: RecordingHostEffects,
     *   vm: DmVm,
     *   stubbed_effects: int
     * }
     */
    public function cloneForPlaytest(SnapshotStore $store, string $stubKind = 'http'): array
    {
        $restored = $this->restore($store);
        $restored['stubbed_effects'] = $restored['effects']->stubPendingForPlaytest($stubKind);

        return $restored;
    }
}
