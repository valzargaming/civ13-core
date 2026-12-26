<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\GameServer;

use Civ13Core\Sidecars\DmVm\ArenaWorldAccess;
use Civ13Core\Sidecars\DmVm\DeterministicRng;
use Civ13Core\Sidecars\DmVm\DmVm;
use Civ13Core\Sidecars\DmVm\FullSnapshotAdapter;
use Civ13Core\Sidecars\DmVm\RecordingHostEffects;
use Civ13Core\Sidecars\NetProto\ActivityFrameBuilder;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SnapshotCodec;
use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\WorldState\AppearanceTable;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\TurfGrid;
use React\EventLoop\LoopInterface;
use React\EventLoop\TimerInterface;

final class GameServer
{
    private FullSnapshotAdapter $adapter;
    private ?TimerInterface $tickTimer = null;

    /** @var array<string, array{builder: ActivityFrameBuilder, cx: int, cy: int, z: int, radius: int}> */
    private array $viewers = [];

    /** @var list<array{action: string, args: array<string, mixed>}> */
    private array $actionQueue = [];

    private int $lastCheckpointEpoch = 0;
    private int $lastCheckpointIconCount = -1;
    private int $lastCheckpointAppCount = -1;

    /**
     * @param array<string, mixed> $meta
     */
    public function __construct(
        private TurfGrid $turfs,
        private EntityArena $entities,
        private AppearanceTable $appearances,
        private ArenaWorldAccess $world,
        private RecordingHostEffects $effects,
        private DmVm $vm,
        private SnapshotStore $store,
        private array $meta = ['game_id' => 'civ13-core-world', 'map_name' => 'Default World'],
        private int $tick = 0,
        private int $generation = 1,
        private int $epoch = 0,
    ) {
        $this->adapter = new FullSnapshotAdapter();
    }

    public static function createFresh(
        SnapshotStore $store,
        int $maxX = 32,
        int $maxY = 32,
        int $maxZ = 1,
        int $seed = 1,
        array $meta = ['game_id' => 'civ13-core-world', 'map_name' => 'Default World'],
    ): self {
        $turfs = new TurfGrid($maxX, $maxY, $maxZ);
        $entities = new EntityArena();
        $appearances = new AppearanceTable();
        $world = new ArenaWorldAccess($entities, 1);
        $effects = new RecordingHostEffects();
        $vm = new DmVm($world, $effects, new DeterministicRng($seed, 0));

        return new self($turfs, $entities, $appearances, $world, $effects, $vm, $store, $meta);
    }

    public function turfs(): TurfGrid
    {
        return $this->turfs;
    }

    public function entities(): EntityArena
    {
        return $this->entities;
    }

    public function appearances(): AppearanceTable
    {
        return $this->appearances;
    }

    public function world(): ArenaWorldAccess
    {
        return $this->world;
    }

    public function effects(): RecordingHostEffects
    {
        return $this->effects;
    }

    public function vm(): DmVm
    {
        return $this->vm;
    }

    public function store(): SnapshotStore
    {
        return $this->store;
    }

    /**
     * @return array<string, mixed>
     */
    public function meta(): array
    {
        return $this->meta;
    }

    public function tick(): int
    {
        return $this->tick;
    }

    public function generation(): int
    {
        return $this->generation;
    }

    public function epoch(): int
    {
        return $this->epoch;
    }

    /**
     * @param array<string, mixed> $args
     */
    public function enqueueAction(string $action, array $args): void
    {
        $this->actionQueue[] = ['action' => $action, 'args' => $args];
    }

    /**
     * @return array{tick: int, executed: int, elapsed_ms: float}
     */
    public function stepOnce(int $instructionBudget = 10_000): array
    {
        $startNs = hrtime(true);
        $this->tick++;
        $this->epoch++;
        $this->world->epoch = $this->epoch;

        $queue = $this->actionQueue;
        $this->actionQueue = [];
        foreach ($queue as $item) {
            $this->applyAction($item['action'], $item['args']);
        }

        $executed = $this->vm->stepTick($this->tick, $instructionBudget);
        $elapsedMs = (hrtime(true) - $startNs) / 1_000_000.0;

        return [
            'tick' => $this->tick,
            'executed' => $executed,
            'elapsed_ms' => $elapsedMs,
        ];
    }

    public function startLoop(LoopInterface $loop, float $intervalSec = 0.05): TimerInterface
    {
        if ($this->tickTimer !== null) {
            $loop->cancelTimer($this->tickTimer);
        }
        $this->tickTimer = $loop->addPeriodicTimer($intervalSec, function (): void {
            $this->stepOnce();
        });

        return $this->tickTimer;
    }

    public function stopLoop(LoopInterface $loop): void
    {
        if ($this->tickTimer !== null) {
            $loop->cancelTimer($this->tickTimer);
            $this->tickTimer = null;
        }
    }

    /**
     * @return array<string, mixed>
     */
    public function openViewer(string $viewerId, int $cx, int $cy, int $z, int $radius): array
    {
        $builder = new ActivityFrameBuilder();
        $this->viewers[$viewerId] = [
            'builder' => $builder,
            'cx' => $cx,
            'cy' => $cy,
            'z' => $z,
            'radius' => $radius,
        ];

        return $builder->buildFrame(
            $this->turfs,
            $this->entities,
            $this->appearances,
            $cx,
            $cy,
            $z,
            $radius,
            $this->epoch,
            true
        );
    }

    /**
     * @return array<string, mixed>|null
     */
    public function pollFrame(string $viewerId, bool $forceReset = false): ?array
    {
        $viewer = $this->viewers[$viewerId] ?? null;
        if ($viewer === null) {
            return null;
        }

        return $viewer['builder']->buildFrame(
            $this->turfs,
            $this->entities,
            $this->appearances,
            $viewer['cx'],
            $viewer['cy'],
            $viewer['z'],
            $viewer['radius'],
            $this->epoch,
            $forceReset
        );
    }

    public function closeViewer(string $viewerId): void
    {
        unset($this->viewers[$viewerId]);
    }

    public function writeBaseSnapshot(?SnapshotStore $targetStore = null): void
    {
        $store = $targetStore ?? $this->store;
        $this->adapter->writeBase(
            $store,
            $this->tick,
            $this->generation,
            $this->meta,
            $this->turfs,
            $this->entities,
            $this->appearances,
            $this->vm
        );
        $this->lastCheckpointEpoch = $this->epoch;
        $this->lastCheckpointIconCount = $this->appearances->iconCount();
        $this->lastCheckpointAppCount = $this->appearances->appearanceCount();
    }

    /**
     * @return array{epoch: int, tick: int}
     */
    public function checkpoint(int $ledgerSeq = 0): array
    {
        $since = $this->lastCheckpointEpoch;
        $pages = [
            ['tag' => SnapshotCodec::TAG_WORLD_META, 'page_id' => 0, 'payload' => json_encode($this->meta, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR)],
        ];
        $iconCount = $this->appearances->iconCount();
        $appCount = $this->appearances->appearanceCount();
        if ($iconCount !== $this->lastCheckpointIconCount || $appCount !== $this->lastCheckpointAppCount) {
            $pages[] = ['tag' => SnapshotCodec::TAG_ICONS_APP, 'page_id' => 0, 'payload' => $this->appearances->encode()];
        }
        foreach ($this->turfs->dirtyChunkPatchesSince($since) as $patch) {
            $pages[] = ['tag' => SnapshotCodec::TAG_TURF_PAGES, 'page_id' => $patch['page_id'], 'payload' => $patch['payload']];
        }
        foreach ($this->entities->dirtyPagePatchesSince($since) as $patch) {
            $pages[] = ['tag' => SnapshotCodec::TAG_ENTITIES, 'page_id' => $patch['page_id'], 'payload' => $patch['payload']];
        }
        foreach ($this->vm->exportSections() as $tag => $bytes) {
            $pages[] = ['tag' => $tag, 'page_id' => 0, 'payload' => $bytes];
        }

        $this->store->appendEpoch($this->epoch, $this->tick, $ledgerSeq, $pages, $this->vm->rng()->stateHash());
        $this->lastCheckpointEpoch = $this->epoch;
        $this->lastCheckpointIconCount = $iconCount;
        $this->lastCheckpointAppCount = $appCount;

        return ['epoch' => $this->epoch, 'tick' => $this->tick];
    }

    /**
     * @return array{version: int, flags: int, tick: int, generation: int, sections: array<int, string>}
     */
    public function compactSnapshot(): array
    {
        $this->generation++;

        return $this->store->compact($this->generation);
    }

    public function handleTopicQuery(string $rawQuery, string $agentToken): string
    {
        $query = ltrim($rawQuery, '?');
        parse_str($query, $params);

        if (!isset($params['agent_control']) || (string) $params['agent_control'] !== '1') {
            return json_encode([
                'game_id' => (string) ($this->meta['game_id'] ?? 'civ13-core-world'),
                'map_name' => (string) ($this->meta['map_name'] ?? 'Default World'),
                'players' => count($this->viewers),
                'round_duration_in_ticks' => $this->tick,
                'tick' => $this->tick,
                'generation' => $this->generation,
                'active_fibers' => count($this->vm->activeFibers()),
                'runtime' => 'reactphp',
            ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
        }

        $providedToken = isset($params['token']) && is_string($params['token']) ? $params['token'] : '';
        if (!Security::tokensEqual($providedToken, $agentToken)) {
            return json_encode(['ok' => false, 'error' => 'unauthorized'], JSON_THROW_ON_ERROR);
        }

        $action = isset($params['action']) && is_string($params['action']) ? $params['action'] : '';
        $args = [];
        if (isset($params['args']) && is_string($params['args']) && $params['args'] !== '') {
            $decoded = json_decode($params['args'], true);
            if (!is_array($decoded)) {
                return json_encode(['ok' => false, 'error' => 'invalid_args'], JSON_THROW_ON_ERROR);
            }
            $args = $decoded;
        }

        return match ($action) {
            'status' => json_encode([
                'ok' => true,
                'tick' => $this->tick,
                'epoch' => $this->epoch,
                'generation' => $this->generation,
                'active_fibers' => count($this->vm->activeFibers()),
                'viewers' => count($this->viewers),
                'runtime' => 'reactphp',
            ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR),
            'watch' => $this->handleWatchAction($args),
            'frame' => $this->handleFrameAction($args),
            'play' => $this->handlePlayAction($args),
            'checkpoint' => json_encode(['ok' => true] + $this->checkpoint((int) ($args['ledger_seq'] ?? 0)), JSON_THROW_ON_ERROR),
            default => json_encode(['ok' => false, 'error' => 'unknown_action'], JSON_THROW_ON_ERROR),
        };
    }

    /**
     * @param array<string, mixed> $args
     */
    private function applyAction(string $action, array $args): void
    {
        match ($action) {
            'move' => $this->world->moveEntity(
                (int) ($args['id'] ?? 0),
                (int) ($args['x'] ?? 1),
                (int) ($args['y'] ?? 1),
                (int) ($args['z'] ?? 1),
                (int) ($args['loc'] ?? 0)
            ),
            'set_var' => isset($args['id'], $args['name']) && is_string($args['name'])
                ? $this->world->setVar((int) $args['id'], $args['name'], $args['value'] ?? null)
                : null,
            'spawn_fiber' => isset($args['proc_id'])
                ? $this->vm->spawnFiber(
                    (int) $args['proc_id'],
                    (int) ($args['self_ref'] ?? 0),
                    is_array($args['args'] ?? null) ? array_values($args['args']) : []
                )
                : null,
            'chat' => $this->effects->emitChat((int) ($args['target'] ?? 0), (string) ($args['message'] ?? '')),
            default => null,
        };
    }

    /**
     * @param array<string, mixed> $args
     */
    private function handleWatchAction(array $args): string
    {
        $viewerId = isset($args['viewer']) && is_string($args['viewer']) && $args['viewer'] !== '' ? $args['viewer'] : 'default';
        $frame = $this->openViewer(
            $viewerId,
            (int) ($args['cx'] ?? 1),
            (int) ($args['cy'] ?? 1),
            (int) ($args['z'] ?? 1),
            max(1, min(15, (int) ($args['radius'] ?? 7)))
        );

        return json_encode(['ok' => true, 'viewer' => $viewerId, 'frame' => $frame], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    /**
     * @param array<string, mixed> $args
     */
    private function handleFrameAction(array $args): string
    {
        $viewerId = isset($args['viewer']) && is_string($args['viewer']) && $args['viewer'] !== '' ? $args['viewer'] : 'default';
        $frame = $this->pollFrame($viewerId, (bool) ($args['reset'] ?? false));
        if ($frame === null) {
            return json_encode(['ok' => false, 'error' => 'unknown_viewer'], JSON_THROW_ON_ERROR);
        }

        return json_encode(['ok' => true, 'viewer' => $viewerId, 'frame' => $frame], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    /**
     * @param array<string, mixed> $args
     */
    private function handlePlayAction(array $args): string
    {
        $do = isset($args['do']) && is_string($args['do']) ? $args['do'] : '';
        if (!in_array($do, ['move', 'set_var', 'chat'], true)) {
            return json_encode(['ok' => false, 'error' => 'invalid_play_action'], JSON_THROW_ON_ERROR);
        }
        $this->enqueueAction($do, $args);

        return json_encode(['ok' => true, 'queued' => true], JSON_THROW_ON_ERROR);
    }
}
