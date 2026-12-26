<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\NetProto;

use Civ13Core\Sidecars\InvalidRequestException;

final class TopicCodec
{
    public const MAGIC = "\x00\x83";
    public const TYPE_NULL = 0x00;
    public const TYPE_STRING = 0x06;
    public const TYPE_FLOAT = 0x2A;

    public static function encodeRequest(string $query): string
    {
        $bodyLen = strlen($query) + 6;
        if ($bodyLen > 0xFFFF) {
            throw new InvalidRequestException('BYOND Topic request exceeds 65535 bytes.');
        }

        return self::MAGIC . pack('n', $bodyLen) . "\x00\x00\x00\x00\x00" . $query . "\x00";
    }

    public static function encodeStringReply(string $text): string
    {
        $bodyLen = strlen($text) + 2;
        if ($bodyLen > 0xFFFF) {
            throw new InvalidRequestException('BYOND Topic string reply exceeds 65535 bytes.');
        }

        return self::MAGIC . pack('n', $bodyLen) . chr(self::TYPE_STRING) . $text . "\x00";
    }

    public static function encodeFloatReply(float $value): string
    {
        return self::MAGIC . pack('n', 5) . chr(self::TYPE_FLOAT) . pack('g', $value);
    }

    public static function decodeRequest(string $bytes): string
    {
        $body = self::unwrapPacket($bytes);
        if (strlen($body) < 6 || substr($body, 0, 5) !== "\x00\x00\x00\x00\x00" || substr($body, -1) !== "\x00") {
            throw new InvalidRequestException('Invalid BYOND Topic request framing.');
        }

        return substr($body, 5, -1);
    }

    /**
     * @return array{type: 'string'|'float'|'null', value: string|float|null}
     */
    public static function decodeReply(string $bytes): array
    {
        $body = self::unwrapPacket($bytes);
        if ($body === '') {
            return ['type' => 'null', 'value' => null];
        }

        $type = ord($body[0]);
        if ($type === self::TYPE_NULL) {
            return ['type' => 'null', 'value' => null];
        }
        if ($type === self::TYPE_STRING) {
            if (substr($body, -1) !== "\x00") {
                throw new InvalidRequestException('BYOND Topic string reply missing trailing NUL.');
            }

            return ['type' => 'string', 'value' => substr($body, 1, -1)];
        }
        if ($type === self::TYPE_FLOAT) {
            if (strlen($body) !== 5) {
                throw new InvalidRequestException('BYOND Topic float reply must be 5 bytes.');
            }
            /** @var array{v: float} $u */
            $u = unpack('gv', substr($body, 1, 4));

            return ['type' => 'float', 'value' => $u['v']];
        }

        throw new InvalidRequestException("Unsupported BYOND Topic reply type byte: {$type}");
    }

    private static function unwrapPacket(string $bytes): string
    {
        if (strlen($bytes) < 4) {
            throw new InvalidRequestException('BYOND Topic packet is truncated.');
        }
        if (substr($bytes, 0, 2) !== self::MAGIC) {
            throw new InvalidRequestException('Invalid BYOND Topic packet magic.');
        }
        /** @var array{len: int} $hdr */
        $hdr = unpack('nlen', substr($bytes, 2, 2));
        if (strlen($bytes) !== 4 + $hdr['len']) {
            throw new InvalidRequestException('BYOND Topic packet length mismatch.');
        }

        return substr($bytes, 4);
    }
}
