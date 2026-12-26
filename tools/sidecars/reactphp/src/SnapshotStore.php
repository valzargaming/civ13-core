<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\TurfGrid;
use RuntimeException;

final class SnapshotStore
{
    private readonly string $basePath;
    private readonly string $walPath;

    public function __construct(string $dir)
    {
        Security::rejectSymlinks($dir, false);
        if (!is_dir($dir) && !mkdir($dir, 0700, true) && !is_dir($dir)) {
            throw new SidecarConfigException("Unable to create snapshot directory: {$dir}");
        }

        $this->basePath = rtrim($dir, '/\\') . DIRECTORY_SEPARATOR . 'base.c13snap';
        $this->walPath = rtrim($dir, '/\\') . DIRECTORY_SEPARATOR . 'pages.c13swal';
        Security::rejectSymlinks($this->basePath, false);
        Security::rejectSymlinks($this->walPath, false);
    }

    /**
     * @param array<int, string> $sections
     */
    public function writeBase(int $tick, int $generation, array $sections, int $flags = 0): void
    {
        $bytes = SnapshotCodec::encodeBase($tick, $generation, $sections, $flags);
        $this->atomicWrite($this->basePath, $bytes);
    }

    /**
     * @return array{version: int, flags: int, tick: int, generation: int, sections: array<int, string>}|null
     */
    public function readBase(): ?array
    {
        Security::rejectSymlinks($this->basePath, false);
        if (!is_file($this->basePath)) {
            return null;
        }
        $bytes = file_get_contents($this->basePath);
        if ($bytes === false) {
            throw new RuntimeException('Unable to read base snapshot file.');
        }

        return SnapshotCodec::decodeBase($bytes);
    }

    /**
     * Appends dirty-page records followed by an epoch commit marker.
     *
     * @param list<array{tag: int, page_id: int, payload: string}> $dirtyPages
     */
    public function appendEpoch(int $epoch, int $tick, int $ledgerSeq, array $dirtyPages, string $rngHash = "\0\0\0\0\0\0\0\0"): void
    {
        Security::rejectSymlinks($this->walPath, false);
        $chunk = '';
        foreach ($dirtyPages as $page) {
            $chunk .= SnapshotCodec::encodeWalPage($epoch, $tick, $page['tag'], $page['page_id'], $page['payload']);
        }
        $chunk .= SnapshotCodec::encodeWalCommit($epoch, $tick, $ledgerSeq, $rngHash);

        $fp = fopen($this->walPath, 'ab');
        if ($fp === false) {
            throw new RuntimeException('Unable to open snapshot WAL for append.');
        }
        try {
            $written = fwrite($fp, $chunk);
            if ($written === false || $written !== strlen($chunk)) {
                throw new RuntimeException('Short write while appending snapshot WAL epoch.');
            }
            fflush($fp);
            if (function_exists('fsync')) {
                @fsync($fp);
            }
        } finally {
            fclose($fp);
        }
    }

    /**
     * Replays committed epochs from pages.c13swal, cleanly ignoring any truncated/uncommitted tail.
     *
     * @return list<array{epoch: int, tick: int, ledger_seq: int, rng_hash: string, pages: list<array{tag: int, page_id: int, payload: string}>}>
     */
    public function replayWal(): array
    {
        Security::rejectSymlinks($this->walPath, false);
        if (!is_file($this->walPath)) {
            return [];
        }
        $data = file_get_contents($this->walPath);
        if ($data === false || $data === '') {
            return [];
        }

        $total = strlen($data);
        $pos = 0;
        $committed = [];
        $pending = [];

        while ($pos + 4 <= $total) {
            $magic = substr($data, $pos, 4);
            if ($magic === SnapshotCodec::WAL_PAGE_MAGIC) {
                if ($pos + 4 + 28 > $total) {
                    break;
                }
                /** @var array{epoch: int, tick: int, tag: int, page_id: int, len: int} $hdr */
                $hdr = unpack('Pepoch/Ptick/Vtag/Vpage_id/Vlen', substr($data, $pos + 4, 28));
                $bodyLen = 28 + $hdr['len'];
                $recLen = 4 + $bodyLen + 8;
                if ($pos + $recLen > $total) {
                    break;
                }
                $body = substr($data, $pos + 4, $bodyLen);
                $expectedHash = substr($data, $pos + 4 + $bodyLen, 8);
                if (!hash_equals($expectedHash, SnapshotCodec::hash64($body))) {
                    break;
                }
                $payload = substr($body, 28, $hdr['len']);
                $pending[$hdr['epoch']][] = [
                    'tag' => $hdr['tag'],
                    'page_id' => $hdr['page_id'],
                    'payload' => $payload,
                ];
                $pos += $recLen;
                continue;
            }

            if ($magic === SnapshotCodec::WAL_COMMIT_MAGIC) {
                $bodyLen = 32;
                $recLen = 4 + $bodyLen + 8;
                if ($pos + $recLen > $total) {
                    break;
                }
                $body = substr($data, $pos + 4, $bodyLen);
                $expectedHash = substr($data, $pos + 4 + $bodyLen, 8);
                if (!hash_equals($expectedHash, SnapshotCodec::hash64($body))) {
                    break;
                }
                /** @var array{epoch: int, tick: int, ledger_seq: int} $hdr */
                $hdr = unpack('Pepoch/Ptick/Pledger_seq', substr($body, 0, 24));
                $rngHash = substr($body, 24, 8);
                $committed[] = [
                    'epoch' => $hdr['epoch'],
                    'tick' => $hdr['tick'],
                    'ledger_seq' => $hdr['ledger_seq'],
                    'rng_hash' => $rngHash,
                    'pages' => $pending[$hdr['epoch']] ?? [],
                ];
                unset($pending[$hdr['epoch']]);
                $pos += $recLen;
                continue;
            }

            // Unknown/corrupt trailing bytes: stop replaying at the last valid committed epoch.
            break;
        }

        return $committed;
    }

    /**
     * Merges base sections with committed WAL epochs, supporting both full-section records (page_id === 0)
     * and incremental TurfGrid chunk patches / EntityArena page patches (page_id > 0).
     *
     * @param array<int, string> $baseSections
     * @param list<array{epoch: int, tick: int, ledger_seq: int, rng_hash: string, pages: list<array{tag: int, page_id: int, payload: string}>}> $epochs
     * @return array{tick: int, sections: array<int, string>}
     */
    public static function applyWalEpochs(array $baseSections, int $baseTick, array $epochs): array
    {
        $sections = $baseSections;
        $tick = $baseTick;
        $turfs = null;
        $entities = null;

        foreach ($epochs as $epochRecord) {
            if ($epochRecord['tick'] > $tick) {
                $tick = $epochRecord['tick'];
            }
            foreach ($epochRecord['pages'] as $page) {
                $tag = $page['tag'];
                $pageId = $page['page_id'];
                $payload = $page['payload'];

                if ($pageId === 0) {
                    if ($tag === SnapshotCodec::TAG_TURF_PAGES) {
                        $turfs = null;
                    } elseif ($tag === SnapshotCodec::TAG_ENTITIES) {
                        $entities = null;
                    }
                    $sections[$tag] = $payload;
                    continue;
                }

                if ($tag === SnapshotCodec::TAG_TURF_PAGES) {
                    if ($turfs === null) {
                        if (!isset($sections[$tag]) || $sections[$tag] === '') {
                            throw new InvalidRequestException('Cannot apply TurfGrid chunk patch without base section.');
                        }
                        $turfs = TurfGrid::decode($sections[$tag]);
                    }
                    $turfs->applyChunkPatch($payload, $epochRecord['epoch']);
                    continue;
                }

                if ($tag === SnapshotCodec::TAG_ENTITIES) {
                    if ($entities === null) {
                        if (!isset($sections[$tag]) || $sections[$tag] === '') {
                            throw new InvalidRequestException('Cannot apply EntityArena page patch without base section.');
                        }
                        $entities = EntityArena::decode($sections[$tag]);
                    }
                    if ($pageId === EntityArena::META_PAGE_ID) {
                        $entities->applyMetaPatch($payload);
                    } else {
                        $entities->applyPagePatch($pageId - 1, $payload);
                    }
                    continue;
                }

                $sections[$tag] = $payload;
            }
        }

        if ($turfs !== null) {
            $sections[SnapshotCodec::TAG_TURF_PAGES] = $turfs->encode();
        }
        if ($entities !== null) {
            $sections[SnapshotCodec::TAG_ENTITIES] = $entities->encode();
        }

        return ['tick' => $tick, 'sections' => $sections];
    }

    /**
     * Atomically compacts base.c13snap + committed WAL epochs into a new base snapshot and truncates the WAL.
     *
     * @return array{version: int, flags: int, tick: int, generation: int, sections: array<int, string>}
     */
    public function compact(int $generation): array
    {
        $base = $this->readBase();
        $flags = $base['flags'] ?? 0;
        $merged = self::applyWalEpochs($base['sections'] ?? [], $base['tick'] ?? 0, $this->replayWal());

        $bytes = SnapshotCodec::encodeBase($merged['tick'], $generation, $merged['sections'], $flags);
        $this->atomicWrite($this->basePath, $bytes);
        if (is_file($this->walPath)) {
            file_put_contents($this->walPath, '');
        }

        return SnapshotCodec::decodeBase($bytes);
    }

    public function walPath(): string
    {
        return $this->walPath;
    }

    public function basePath(): string
    {
        return $this->basePath;
    }

    private function atomicWrite(string $targetPath, string $bytes): void
    {
        Security::rejectSymlinks($targetPath, false);
        $tmpPath = $targetPath . '.tmp.' . getmypid() . '.' . bin2hex(random_bytes(4));
        $written = file_put_contents($tmpPath, $bytes, LOCK_EX);
        if ($written === false || $written !== strlen($bytes)) {
            @unlink($tmpPath);
            throw new RuntimeException("Failed writing temporary snapshot file: {$tmpPath}");
        }
        if (!rename($tmpPath, $targetPath)) {
            @unlink($tmpPath);
            throw new RuntimeException("Failed atomically replacing snapshot file: {$targetPath}");
        }
    }
}
