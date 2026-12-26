<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

final class ProcRustgFrameCodec
{
    public const MAX_FRAME_BYTES = 16_777_216;
    public const HEADER_BYTES = 13; // u32le total_len + u8 code + u64le req_id
    public const MIN_TOTAL_LEN = 9; // u8 code + u64le req_id

    public const STATUS_OK = 0;
    public const STATUS_ERR_INVALID = 1;
    public const STATUS_ERR_LIMIT = 2;
    public const STATUS_ERR_WORKER = 3;

    public const OP_AUTH = 0x00;
    public const OP_PING = 0x01;
    public const OP_AC_REPLACE = 0x02;
    public const OP_NOISE_2D = 0x03;
    public const OP_NOISE_2D_BATCH = 0x04;
    public const OP_DMI_STRIP_METADATA = 0x05;

    private string $buffer = '';

    public static function encodeFrame(int $code, int $reqId, string $payload = ''): string
    {
        if ($code < 0 || $code > 255) {
            throw new InvalidRequestException('Frame op/status code must fit in a single byte.');
        }
        $totalLen = self::MIN_TOTAL_LEN + strlen($payload);
        if ($totalLen > self::MAX_FRAME_BYTES) {
            throw new PayloadTooLargeException('Frame exceeds maximum allowed size.');
        }

        return pack('VCP', $totalLen, $code, $reqId) . $payload;
    }

    /**
     * @return list<array{code: int, req_id: int, payload: string}>
     */
    public function feed(string $chunk): array
    {
        $this->buffer .= $chunk;
        $frames = [];

        while (strlen($this->buffer) >= 4) {
            /** @var array{len: int} $head */
            $head = unpack('Vlen', substr($this->buffer, 0, 4));
            $totalLen = $head['len'];

            if ($totalLen < self::MIN_TOTAL_LEN) {
                $this->buffer = '';
                throw new InvalidRequestException('Frame total_len is smaller than header minimum.');
            }
            if ($totalLen > self::MAX_FRAME_BYTES) {
                $this->buffer = '';
                throw new PayloadTooLargeException('Frame total_len exceeds maximum allowed size.');
            }

            $wireLen = 4 + $totalLen;
            if (strlen($this->buffer) < $wireLen) {
                break;
            }

            /** @var array{code: int, req_id: int} $meta */
            $meta = unpack('Ccode/Preq_id', substr($this->buffer, 4, self::MIN_TOTAL_LEN));
            $payload = substr($this->buffer, self::HEADER_BYTES, $totalLen - self::MIN_TOTAL_LEN);
            $this->buffer = substr($this->buffer, $wireLen);

            $frames[] = [
                'code' => $meta['code'],
                'req_id' => $meta['req_id'],
                'payload' => $payload,
            ];
        }

        return $frames;
    }
}
