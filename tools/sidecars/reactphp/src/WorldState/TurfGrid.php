<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\WorldState;

use InvalidArgumentException;
use Civ13Core\Sidecars\InvalidRequestException;

final class TurfGrid
{
    public const CHUNK_SIZE = 16;
    public const CELL_BYTES = 12; // V type_id + V appearance_id + V flags
    public const CHUNK_BYTES = self::CHUNK_SIZE * self::CHUNK_SIZE * self::CELL_BYTES; // 3072 bytes

    /** @var array<string, string> Packed binary chunk buffers keyed by "z:cx:cy" */
    private array $chunks = [];
    /** @var array<string, int> Last modified epoch per chunk key */
    private array $dirtyEpochs = [];

    private readonly string $emptyChunk;

    public function __construct(
        private readonly int $maxX,
        private readonly int $maxY,
        private readonly int $maxZ,
    ) {
        if ($this->maxX < 1 || $this->maxY < 1 || $this->maxZ < 1) {
            throw new InvalidArgumentException('TurfGrid dimensions must be positive.');
        }
        $this->emptyChunk = str_repeat("\0", self::CHUNK_BYTES);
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

    /**
     * @return array{type_id: int, appearance_id: int, flags: int}
     */
    public function getTurf(int $x, int $y, int $z): array
    {
        $this->assertInBounds($x, $y, $z);
        [$key, $offset] = $this->locate($x, $y, $z);
        $chunk = $this->chunks[$key] ?? null;
        if ($chunk === null) {
            return ['type_id' => 0, 'appearance_id' => 0, 'flags' => 0];
        }

        /** @var array{type_id: int, appearance_id: int, flags: int} $cell */
        $cell = unpack('Vtype_id/Vappearance_id/Vflags', substr($chunk, $offset, self::CELL_BYTES));

        return $cell;
    }

    public function setTurf(int $x, int $y, int $z, int $typeId, int $appearanceId, int $flags = 0, int $epoch = 1): void
    {
        $this->assertInBounds($x, $y, $z);
        [$key, $offset] = $this->locate($x, $y, $z);
        $chunk = $this->chunks[$key] ?? $this->emptyChunk;
        $packed = pack('VVV', $typeId, $appearanceId, $flags);
        $chunk = substr_replace($chunk, $packed, $offset, self::CELL_BYTES);
        $this->chunks[$key] = $chunk;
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
                $dirty[$key] = $this->chunks[$key];
            }
        }

        return $dirty;
    }

    public function chunkDirtyEpoch(string $chunkKey): int
    {
        return $this->dirtyEpochs[$chunkKey] ?? 0;
    }

    public function applyChunk(string $chunkKey, string $packed, int $epoch = 0): void
    {
        if (strlen($packed) !== self::CHUNK_BYTES) {
            throw new InvalidRequestException('Invalid TurfGrid chunk byte length.');
        }
        $this->chunks[$chunkKey] = $packed;
        if ($epoch > 0) {
            $this->dirtyEpochs[$chunkKey] = $epoch;
        }
    }

    public function encode(): string
    {
        ksort($this->chunks, SORT_STRING);
        $out = pack('VVVV', $this->maxX, $this->maxY, $this->maxZ, count($this->chunks));
        foreach ($this->chunks as $key => $buffer) {
            $out .= pack('n', strlen($key)) . $key . $buffer;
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
            $key = substr($bytes, $pos, $kh['klen']);
            $pos += $kh['klen'];
            $grid->chunks[$key] = substr($bytes, $pos, self::CHUNK_BYTES);
            $pos += self::CHUNK_BYTES;
        }

        return $grid;
    }

    private function assertInBounds(int $x, int $y, int $z): void
    {
        if ($x < 1 || $x > $this->maxX || $y < 1 || $y > $this->maxY || $z < 1 || $z > $this->maxZ) {
            throw new InvalidArgumentException("Turf coordinate out of bounds: ({$x}, {$y}, {$z})");
        }
    }

    /**
     * @return array{0: string, 1: int}
     */
    private function locate(int $x, int $y, int $z): array
    {
        $cx = intdiv($x - 1, self::CHUNK_SIZE);
        $cy = intdiv($y - 1, self::CHUNK_SIZE);
        $lx = ($x - 1) % self::CHUNK_SIZE;
        $ly = ($y - 1) % self::CHUNK_SIZE;

        return ["{$z}:{$cx}:{$cy}", ($ly * self::CHUNK_SIZE + $lx) * self::CELL_BYTES];
    }
}
