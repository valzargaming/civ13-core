<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

use PDO;
use RuntimeException;
use Throwable;

final class SqliteObjectStore
{
    private ?PDO $pdo;
    private readonly string $dbPath;

    public function __construct(string $dbPath)
    {
        $this->dbPath = Security::rejectSymlinks($dbPath, true);

        $dir = dirname($this->dbPath);
        if ($dir !== '' && $dir !== '.' && !is_dir($dir)) {
            if (!mkdir($dir, 0700, true) && !is_dir($dir)) {
                throw new SidecarConfigException("Unable to create database directory: {$dir}");
            }
        }

        $this->pdo = new PDO('sqlite:' . $this->dbPath, null, null, [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_EMULATE_PREPARES => false,
        ]);

        $this->pdo->exec('PRAGMA journal_mode = WAL;');
        $this->pdo->exec('PRAGMA synchronous = FULL;');
        $this->pdo->exec('PRAGMA busy_timeout = 5000;');
        $this->pdo->exec(
            'CREATE TABLE IF NOT EXISTS unloaded_objects (
                store_key TEXT PRIMARY KEY,
                payload_json TEXT NOT NULL,
                updated_at INTEGER NOT NULL
            );'
        );
    }

    public function getObject(string $key): ?string
    {
        $pdo = $this->requirePdo();
        $stmt = $pdo->prepare('SELECT payload_json FROM unloaded_objects WHERE store_key = :key;');
        $stmt->execute([':key' => $key]);
        $row = $stmt->fetchColumn();

        return is_string($row) ? $row : null;
    }

    public function putObject(string $key, string $payloadJson): void
    {
        $pdo = $this->requirePdo();
        $pdo->exec('BEGIN IMMEDIATE;');
        try {
            $stmt = $pdo->prepare(
                'INSERT INTO unloaded_objects (store_key, payload_json, updated_at)
                 VALUES (:key, :payload, :updated_at)
                 ON CONFLICT(store_key) DO UPDATE SET
                     payload_json = excluded.payload_json,
                     updated_at = excluded.updated_at;'
            );
            $stmt->execute([
                ':key' => $key,
                ':payload' => $payloadJson,
                ':updated_at' => time(),
            ]);
            $pdo->exec('COMMIT;');
        } catch (Throwable $e) {
            if ($pdo->inTransaction()) {
                try {
                    $pdo->exec('ROLLBACK;');
                } catch (Throwable) {
                }
            }
            throw $e;
        }
    }

    public function deleteObject(string $key): bool
    {
        $pdo = $this->requirePdo();
        $pdo->exec('BEGIN IMMEDIATE;');
        try {
            $stmt = $pdo->prepare('DELETE FROM unloaded_objects WHERE store_key = :key;');
            $stmt->execute([':key' => $key]);
            $deleted = $stmt->rowCount() > 0;
            $pdo->exec('COMMIT;');

            return $deleted;
        } catch (Throwable $e) {
            if ($pdo->inTransaction()) {
                try {
                    $pdo->exec('ROLLBACK;');
                } catch (Throwable) {
                }
            }
            throw $e;
        }
    }

    /**
     * Online consistent backup via SQLite VACUUM INTO for freeze-free live playtest clones.
     */
    public function backupTo(string $destPath): void
    {
        $pdo = $this->requirePdo();
        Security::rejectSymlinks($destPath, true);
        if (file_exists($destPath)) {
            throw new SidecarConfigException("Backup destination already exists: {$destPath}");
        }
        $destDir = dirname($destPath);
        if ($destDir !== '' && $destDir !== '.' && !is_dir($destDir)) {
            if (!mkdir($destDir, 0700, true) && !is_dir($destDir)) {
                throw new SidecarConfigException("Unable to create backup directory: {$destDir}");
            }
        }

        $quoted = $pdo->quote($destPath);
        if ($quoted === false) {
            throw new RuntimeException('Unable to quote backup destination path.');
        }
        $pdo->exec("VACUUM INTO {$quoted};");
    }

    public function close(): void
    {
        $this->pdo = null;
    }

    private function requirePdo(): PDO
    {
        if ($this->pdo === null) {
            throw new RuntimeException('SqliteObjectStore is closed.');
        }

        return $this->pdo;
    }
}
