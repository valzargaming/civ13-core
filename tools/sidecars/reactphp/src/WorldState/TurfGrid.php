<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\WorldState;

use InvalidArgumentException;
use Civ13Core\Sidecars\InvalidRequestException;

final class TurfGrid
{
    public const CHUNK_SIZE = 16;
    public const CELL_INTS = 3; // type_id, appearance_id, flags
    public const CHUNK_INTS = self::CHUNK_SIZE * self::CHUNK_SIZE * self::CELL_INTS; // 768 ints
    public const CELL_BYTES = 12; // V type_id + V appearance_id + V flags
    public const CHUNK_BYTES = self::CHUNK_SIZE * self::CHUNK_SIZE * self::CELL_BYTES; // 3072 bytes
    public const CHUNK_PATCH_HEADER_BYTES = 12; // V z + V cx + V cy
    public const CHUNK_PATCH_BYTES = self::CHUNK_PATCH_HEADER_BYTES + self::CHUNK_BYTES; // 3084 bytes

    /** @var array<int, array<int, int>> Flat 768-int chunk arrays keyed by packed int (z<<32 | cy<<16 | cx) */
    private array $chunks = [];
    /** @var array<int, int> Last modified epoch per packed int chunk key */
    private array $dirtyEpochs = [];

    /** @var array<int, int> */
    private readonly array $emptyChunk;

    public function __construct(
        private readonly int $maxX,
        private readonly int $maxY,
        private readonly int $maxZ,
    ) {
        if ($this->maxX < 1 || $this->maxY < 1 || $this->maxZ < 1) {
            throw new InvalidArgumentException('TurfGrid dimensions must be positive.');
        }
        $this->emptyChunk = array_fill(0, self::CHUNK_INTS, 0);
    }

    public function maxX(): int
    {
        return $this->maxX;
    }

    public function maxY(): int
    {
        return $this->maxY;
    }

    public function maxZ(): int
    {
        return $this->maxZ;
    }

    public static function chunkKeyInt(int $z, int $cx, int $cy): int
    {
        return ($z << 32) | (($cy & 0xFFFF) << 16) | ($cx & 0xFFFF);
    }

    public static function chunkKeyString(int $key): string
    {
        $cx = $key & 0xFFFF;
        $cy = ($key >> 16) & 0xFFFF;
        $z = $key >> 32;

        return "{$z}:{$cx}:{$cy}";
    }

    public static function parseChunkKey(string $chunkKey): int
    {
        $parts = explode(':', $chunkKey, 3);
        if (count($parts) !== 3 || !ctype_digit($parts[0]) || !ctype_digit($parts[1]) || !ctype_digit($parts[2])) {
            throw new InvalidRequestException("Invalid TurfGrid chunk key: {$chunkKey}");
        }

        return self::chunkKeyInt((int) $parts[0], (int) $parts[1], (int) $parts[2]);
    }

    public static function chunkWalPageId(int $z, int $cx, int $cy): int
    {
        return 1 + (((($z - 1) & 0xFF) << 20) | (($cy & 0x3FF) << 10) | ($cx & 0x3FF));
    }

    /**
     * @return array{type_id: int, appearance_id: int, flags: int}
     */
    public function getTurf(int $x, int $y, int $z): array
    {
        if ($x < 1 || $x > $this->maxX || $y < 1 || $y > $this->maxY || $z < 1 || $z > $this->maxZ) {
            throw new InvalidArgumentException("Turf coordinate out of bounds: ({$x}, {$y}, {$z})");
        }
        $xm = $x - 1;
        $ym = $y - 1;
        $key = ($z << 32) | (($ym >> 4) << 16) | ($xm >> 4);
        $chunk = $this->chunks[$key] ?? null;
        if ($chunk === null) {
            return ['type_id' => 0, 'appearance_id' => 0, 'flags' => 0];
        }
        $base = ((($ym & 15) << 4) | ($xm & 15)) * self::CELL_INTS;

        return [
            'type_id' => $chunk[$base],
            'appearance_id' => $chunk[$base + 1],
            'flags' => $chunk[$base + 2],
        ];
    }

    public function getTurfAppearance(int $x, int $y, int $z): int
    {
        $xm = $x - 1;
        $ym = $y - 1;
        $key = ($z << 32) | (($ym >> 4) << 16) | ($xm >> 4);
        $chunk = $this->chunks[$key] ?? null;
        if ($chunk === null) {
            return 0;
        }
        $base = ((($ym & 15) << 4) | ($xm & 15)) * self::CELL_INTS;

        return $chunk[$base + 1];
    }

    public function setTurf(int $x, int $y, int $z, int $typeId, int $appearanceId, int $flags = 0, int $epoch = 1): void
    {
        if ($x < 1 || $x > $this->maxX || $y < 1 || $y > $this->maxY || $z < 1 || $z > $this->maxZ) {
            throw new InvalidArgumentException("Turf coordinate out of bounds: ({$x}, {$y}, {$z})");
        }
        $xm = $x - 1;
        $ym = $y - 1;
        $key = ($z << 32) | (($ym >> 4) << 16) | ($xm >> 4);
        $base = ((($ym & 15) << 4) | ($xm & 15)) * self::CELL_INTS;

        if (!isset($this->chunks[$key])) {
            $this->chunks[$key] = $this->emptyChunk;
        }
        $this->chunks[$key][$base] = $typeId & 0xFFFFFFFF;
        $this->chunks[$key][$base + 1] = $appearanceId & 0xFFFFFFFF;
        $this->chunks[$key][$base + 2] = $flags & 0xFFFFFFFF;
        $this->dirtyEpochs[$key] = $epoch;
    }

    /**
     * @return array<string, string> Chunk key => packed binary buffer for chunks modified strictly after $sinceEpoch.
     */
    public function dirtyChunksSince(int $sinceEpoch): array
    {
        $dirty = [];
        foreach ($this->dirtyEpochs as $key => $epoch) {
            if ($epoch > $sinceEpoch && isset($this->chunks[$key])) {
                $dirty[self::chunkKeyString($key)] = pack('V768', ...$this->chunks[$key]);
            }
        }

        return $dirty;
    }

    /**
     * @return list<array{page_id: int, payload: string}> Incremental WAL chunk patches for chunks modified strictly after $sinceEpoch.
     */
    public function dirtyChunkPatchesSince(int $sinceEpoch): array
    {
        $patches = [];
        foreach ($this->dirtyEpochs as $key => $epoch) {
            if ($epoch <= $sinceEpoch || !isset($this->chunks[$key])) {
                continue;
            }
            $cx = $key & 0xFFFF;
            $cy = ($key >> 16) & 0xFFFF;
            $z = $key >> 32;
            $patches[] = [
                'page_id' => self::chunkWalPageId($z, $cx, $cy),
                'payload' => pack('VVV', $z, $cx, $cy) . pack('V768', ...$this->chunks[$key]),
            ];
        }

        return $patches;
    }

    public function chunkDirtyEpoch(string $chunkKey): int
    {
        return $this->dirtyEpochs[self::parseChunkKey($chunkKey)] ?? 0;
    }

    public function chunkDirtyEpochByIntKey(int $chunkKey): int
    {
        return $this->dirtyEpochs[$chunkKey] ?? 0;
    }

    public function applyChunk(string $chunkKey, string $packed, int $epoch = 0): void
    {
        if (strlen($packed) !== self::CHUNK_BYTES) {
            throw new InvalidRequestException('Invalid TurfGrid chunk byte length.');
        }
        $key = self::parseChunkKey($chunkKey);
        $this->chunks[$key] = self::unpackChunk($packed);
        if ($epoch > 0) {
            $this->dirtyEpochs[$key] = $epoch;
        }
    }

    public function applyChunkPatch(string $patch, int $epoch = 0): void
    {
        if (strlen($patch) !== self::CHUNK_PATCH_BYTES) {
            throw new InvalidRequestException('Invalid TurfGrid chunk patch byte length.');
        }
        /** @var array{z: int, cx: int, cy: int} $hdr */
        $hdr = unpack('Vz/Vcx/Vcy', substr($patch, 0, self::CHUNK_PATCH_HEADER_BYTES));
        $key = self::chunkKeyInt($hdr['z'], $hdr['cx'], $hdr['cy']);
        $this->chunks[$key] = self::unpackChunk(substr($patch, self::CHUNK_PATCH_HEADER_BYTES, self::CHUNK_BYTES));
        if ($epoch > 0) {
            $this->dirtyEpochs[$key] = $epoch;
        }
    }

    public function encode(): string
    {
        $byString = [];
        foreach ($this->chunks as $key => $chunk) {
            $byString[self::chunkKeyString($key)] = $chunk;
        }
        ksort($byString, SORT_STRING);

        $out = pack('VVVV', $this->maxX, $this->maxY, $this->maxZ, count($byString));
        foreach ($byString as $strKey => $chunk) {
            $out .= pack('n', strlen($strKey)) . $strKey . pack('V768', ...$chunk);
        }

        return $out;
    }

    public static function decode(string $bytes): self
    {
        if (strlen($bytes) < 16) {
            throw new InvalidRequestException('Truncated TurfGrid header.');
        }
        /** @var array{max_x: int, max_y: int, max_z: int, count: int} $hdr */
        $hdr = unpack('Vmax_x/Vmax_y/Vmax_z/Vcount', substr($bytes, 0, 16));
        $grid = new self($hdr['max_x'], $hdr['max_y'], $hdr['max_z']);

        $pos = 16;
        $total = strlen($bytes);
        for ($i = 0; $i < $hdr['count']; $i++) {
            if ($pos + 2 > $total) {
                throw new InvalidRequestException('Truncated TurfGrid chunk key length.');
            }
            /** @var array{klen: int} $kh */
            $kh = unpack('nklen', substr($bytes, $pos, 2));
            $pos += 2;
            if ($pos + $kh['klen'] + self::CHUNK_BYTES > $total) {
                throw new InvalidRequestException('Truncated TurfGrid chunk payload.');
            }
            $strKey = substr($bytes, $pos, $kh['klen']);
            $pos += $kh['klen'];
            $packed = substr($bytes, $pos, self::CHUNK_BYTES);
            $pos += self::CHUNK_BYTES;

            $grid->chunks[self::parseChunkKey($strKey)] = self::unpackChunk($packed);
        }

        return $grid;
    }

    /**
     * @return array<int, int>
     */
    private static function unpackChunk(string $packed): array
    {
        /** @var array<int, int> $ints */
        $ints = unpack('V768', $packed);

        return array_values($ints);
    }
}
