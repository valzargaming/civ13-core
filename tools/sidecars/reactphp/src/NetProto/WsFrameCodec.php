<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\NetProto;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\PayloadTooLargeException;

final class WsFrameCodec
{
    public const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
    public const MAX_FRAME_BYTES = 4_194_304;

    private string $buffer = '';

    public static function computeAcceptKey(string $clientKey): string
    {
        return base64_encode(sha1(trim($clientKey) . self::WS_GUID, true));
    }

    public static function encodeFrame(string $payload, int $opcode = 0x01, bool $masked = false): string
    {
        $len = strlen($payload);
        if ($len > self::MAX_FRAME_BYTES) {
            throw new PayloadTooLargeException('WebSocket frame exceeds maximum allowed size.');
        }

        $header = chr(0x80 | ($opcode & 0x0F));
        $maskBit = $masked ? 0x80 : 0x00;

        if ($len <= 125) {
            $header .= chr($maskBit | $len);
        } elseif ($len <= 0xFFFF) {
            $header .= chr($maskBit | 126) . pack('n', $len);
        } else {
            $header .= chr($maskBit | 127) . pack('J', $len);
        }

        if (!$masked) {
            return $header . $payload;
        }

        $maskKey = random_bytes(4);
        $maskedPayload = $payload ^ str_repeat($maskKey, intdiv($len, 4) + 1);

        return $header . $maskKey . substr($maskedPayload, 0, $len);
    }

    /**
     * @return list<array{fin: bool, opcode: int, payload: string}>
     */
    public function feed(string $chunk): array
    {
        $this->buffer .= $chunk;
        $frames = [];

        while (strlen($this->buffer) >= 2) {
            $b0 = ord($this->buffer[0]);
            $b1 = ord($this->buffer[1]);
            $fin = ($b0 & 0x80) !== 0;
            $opcode = $b0 & 0x0F;
            $masked = ($b1 & 0x80) !== 0;
            $lenCode = $b1 & 0x7F;
            $offset = 2;

            if ($lenCode === 126) {
                if (strlen($this->buffer) < 4) {
                    break;
                }
                /** @var array{len: int} $u */
                $u = unpack('nlen', substr($this->buffer, 2, 2));
                $payloadLen = $u['len'];
                $offset = 4;
            } elseif ($lenCode === 127) {
                if (strlen($this->buffer) < 10) {
                    break;
                }
                /** @var array{len: int} $u */
                $u = unpack('Jlen', substr($this->buffer, 2, 8));
                $payloadLen = $u['len'];
                $offset = 10;
            } else {
                $payloadLen = $lenCode;
            }

            if ($payloadLen < 0 || $payloadLen > self::MAX_FRAME_BYTES) {
                $this->buffer = '';
                throw new PayloadTooLargeException('WebSocket payload length exceeds maximum allowed size.');
            }

            $maskLen = $masked ? 4 : 0;
            $frameLen = $offset + $maskLen + $payloadLen;
            if (strlen($this->buffer) < $frameLen) {
                break;
            }

            if ($masked) {
                $maskKey = substr($this->buffer, $offset, 4);
                $raw = substr($this->buffer, $offset + 4, $payloadLen);
                $payload = $raw ^ str_repeat($maskKey, intdiv($payloadLen, 4) + 1);
                $payload = substr($payload, 0, $payloadLen);
            } else {
                $payload = substr($this->buffer, $offset, $payloadLen);
            }

            $this->buffer = substr($this->buffer, $frameLen);
            if ($opcode > 0x0A) {
                throw new InvalidRequestException("Invalid WebSocket opcode: {$opcode}");
            }

            $frames[] = [
                'fin' => $fin,
                'opcode' => $opcode,
                'payload' => $payload,
            ];
        }

        return $frames;
    }
}
