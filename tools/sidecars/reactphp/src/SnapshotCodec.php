<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

final class SnapshotCodec
{
    public const BASE_MAGIC = "C13SNAP\0";
    public const END_MAGIC = "C13SEND\0";
    public const WAL_PAGE_MAGIC = "C13P";
    public const WAL_COMMIT_MAGIC = "C13C";
    public const FORMAT_VERSION = 1;

    public const TAG_WORLD_META = 1;
    public const TAG_ICONS_APP = 2;
    public const TAG_TURF_PAGES = 3;
    public const TAG_ENTITIES = 4;
    public const TAG_VM_HEAP = 5;
    public const TAG_VM_FIBERS = 6;
    public const TAG_VM_TIMERS = 7;
    public const TAG_VM_SIGNALS = 8;
    public const TAG_VM_RNG = 9;
    public const TAG_EFFECTS_IO = 10;

    public static function hash64(string $bytes): string
    {
        return substr(hash('sha256', $bytes, true), 0, 8);
    }

    /**
     * @param array<int, string> $sections Map of section tag => raw section bytes.
     */
    public static function encodeBase(int $tick, int $generation, array $sections, int $flags = 0): string
    {
        ksort($sections, SORT_NUMERIC);
        $header = self::BASE_MAGIC . pack('VVPP', self::FORMAT_VERSION, $flags, $tick, $generation);
        $body = '';
        $entries = '';
        $cursor = strlen($header);

        foreach ($sections as $tag => $data) {
            if (!is_int($tag) || $tag < 1 || !is_string($data)) {
                throw new InvalidRequestException('Snapshot sections must map positive integer tags to byte strings.');
            }
            $len = strlen($data);
            $entries .= pack('VPP', $tag, $cursor, $len) . self::hash64($data);
            $body .= $data;
            $cursor += $len;
        }

        $dirOffset = $cursor;
        $directory = pack('V', count($sections)) . $entries;
        $trailer = pack('P', $dirOffset) . self::hash64($directory) . self::END_MAGIC;

        return $header . $body . $directory . $trailer;
    }

    /**
     * @return array{version: int, flags: int, tick: int, generation: int, sections: array<int, string>}
     */
    public static function decodeBase(string $bytes): array
    {
        $minLen = 32 + 4 + 24;
        if (strlen($bytes) < $minLen) {
            throw new InvalidRequestException('Snapshot container is truncated.');
        }
        if (substr($bytes, 0, 8) !== self::BASE_MAGIC) {
            throw new InvalidRequestException('Invalid C13SNAP header magic.');
        }
        if (substr($bytes, -8) !== self::END_MAGIC) {
            throw new InvalidRequestException('Invalid C13SEND trailer magic.');
        }

        /** @var array{version: int, flags: int, tick: int, generation: int} $hdr */
        $hdr = unpack('Vversion/Vflags/Ptick/Pgeneration', substr($bytes, 8, 24));
        if ($hdr['version'] !== self::FORMAT_VERSION) {
            throw new InvalidRequestException('Unsupported C13SNAP version.');
        }

        $trailerStart = strlen($bytes) - 24;
        /** @var array{dir_offset: int} $tr */
        $tr = unpack('Pdir_offset', substr($bytes, $trailerStart, 8));
        $dirOffset = $tr['dir_offset'];
        $expectedDirHash = substr($bytes, $trailerStart + 8, 8);

        if ($dirOffset < 32 || $dirOffset + 4 > $trailerStart) {
            throw new InvalidRequestException('Invalid C13SNAP directory offset.');
        }

        $directory = substr($bytes, $dirOffset, $trailerStart - $dirOffset);
        if (!hash_equals($expectedDirHash, self::hash64($directory))) {
            throw new InvalidRequestException('C13SNAP directory integrity hash mismatch.');
        }

        /** @var array{count: int} $dirHdr */
        $dirHdr = unpack('Vcount', substr($directory, 0, 4));
        $count = $dirHdr['count'];
        $expectedDirLen = 4 + $count * 28;
        if (strlen($directory) !== $expectedDirLen) {
            throw new InvalidRequestException('C13SNAP directory entry count mismatch.');
        }

        $sections = [];
        for ($i = 0; $i < $count; $i++) {
            $entry = substr($directory, 4 + $i * 28, 28);
            /** @var array{tag: int, offset: int, len: int} $meta */
            $meta = unpack('Vtag/Poffset/Plen', substr($entry, 0, 20));
            $expectedHash = substr($entry, 20, 8);
            if ($meta['offset'] < 32 || $meta['offset'] + $meta['len'] > $dirOffset) {
                throw new InvalidRequestException('C13SNAP section bounds out of range.');
            }
            $data = substr($bytes, $meta['offset'], $meta['len']);
            if (!hash_equals($expectedHash, self::hash64($data))) {
                throw new InvalidRequestException("C13SNAP section {$meta['tag']} integrity hash mismatch.");
            }
            $sections[$meta['tag']] = $data;
        }

        return [
            'version' => $hdr['version'],
            'flags' => $hdr['flags'],
            'tick' => $hdr['tick'],
            'generation' => $hdr['generation'],
            'sections' => $sections,
        ];
    }

    public static function encodeWalPage(int $epoch, int $tick, int $tag, int $pageId, string $payload): string
    {
        $body = pack('PPVVV', $epoch, $tick, $tag, $pageId, strlen($payload)) . $payload;

        return self::WAL_PAGE_MAGIC . $body . self::hash64($body);
    }

    public static function encodeWalCommit(int $epoch, int $tick, int $ledgerSeq, string $rngHash = "\0\0\0\0\0\0\0\0"): string
    {
        if (strlen($rngHash) !== 8) {
            $rngHash = self::hash64($rngHash);
        }
        $body = pack('PPP', $epoch, $tick, $ledgerSeq) . $rngHash;

        return self::WAL_COMMIT_MAGIC . $body . self::hash64($body);
    }
}
