<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\GameServer;

use Civ13Core\Sidecars\DmVm\FullSnapshotAdapter;
use Civ13Core\Sidecars\ProcHttpHandler;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SidecarConfigException;
use Civ13Core\Sidecars\SnapshotStore;
use Civ13Core\Sidecars\SqliteObjectStore;

/**
 * Spawns an isolated mid-round live playtest clone from a running GameServer + SqliteObjectStore.
 */
final class PlaytestCloneHarness
{
    /**
     * @param callable(\Civ13Core\Sidecars\DmVm\DmVm): void $registerProcs
     * @return array{
     *   server: GameServer,
     *   db: SqliteObjectStore,
     *   http_handler: ProcHttpHandler,
     *   outbox_path: string,
     *   stubbed_effects: int
     * }
     */
    public static function cloneFrom(
        GameServer $production,
        SqliteObjectStore $productionDb,
        string $cloneDir,
        string $httpToken,
        callable $registerProcs,
    ): array {
        Security::rejectSymlinks($cloneDir, false);
        if (!is_dir($cloneDir) && !mkdir($cloneDir, 0700, true) && !is_dir($cloneDir)) {
            throw new SidecarConfigException("Unable to create playtest clone directory: {$cloneDir}");
        }

        $snapDir = rtrim($cloneDir, '/\\') . DIRECTORY_SEPARATOR . 'snapshot';
        $dbPath = rtrim($cloneDir, '/\\') . DIRECTORY_SEPARATOR . 'state.sqlite';
        $outboxPath = rtrim($cloneDir, '/\\') . DIRECTORY_SEPARATOR . 'http_outbox.jsonl';

        // 1. Write consistent 10-section C13SNAP base snapshot without mutating production.
        $cloneStore = new SnapshotStore($snapDir);
        $production->writeBaseSnapshot($cloneStore);

        // 2. Online backup of SQLite WAL store into isolated clone database.
        $productionDb->backupTo($dbPath);
        $cloneDb = new SqliteObjectStore($dbPath);

        // 3. Sink-mode HTTP handler prevents outbound webhooks from leaving the playtest clone.
        $httpHandler = new ProcHttpHandler($httpToken, 'sink', $outboxPath);

        // 4. Restore full World+VM clone and deterministically stub pending external HTTP effects.
        $adapter = new FullSnapshotAdapter();
        $restored = $adapter->cloneForPlaytest($cloneStore, 'http');
        $registerProcs($restored['vm']);

        $cloneServer = new GameServer(
            $restored['turfs'],
            $restored['entities'],
            $restored['appearances'],
            $restored['world'],
            $restored['effects'],
            $restored['vm'],
            $cloneStore,
            $restored['meta'],
            $restored['tick'],
            $restored['generation'],
            $restored['tick']
        );

        return [
            'server' => $cloneServer,
            'db' => $cloneDb,
            'http_handler' => $httpHandler,
            'outbox_path' => $outboxPath,
            'stubbed_effects' => $restored['stubbed_effects'],
        ];
    }
}
