<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

final class ProcRustgWorker
{
    private const PNG_SIGNATURE = "\x89PNG\r\n\x1a\n";
    private const STRIP_CHUNKS = ['tEXt', 'iTXt', 'tIME'];

    /**
     * @return array{status: int, payload: string}
     */
    public function handle(int $op, int $reqId, string $payload): array
    {
        return match ($op) {
            ProcRustgFrameCodec::OP_PING => [
                'status' => ProcRustgFrameCodec::STATUS_OK,
                'payload' => 'pong',
            ],
            ProcRustgFrameCodec::OP_AC_REPLACE => $this->handleAcReplace($payload),
            ProcRustgFrameCodec::OP_NOISE_2D => $this->handleNoise2d($payload),
            ProcRustgFrameCodec::OP_NOISE_2D_BATCH => $this->handleNoise2dBatch($payload),
            ProcRustgFrameCodec::OP_DMI_STRIP_METADATA => $this->handleDmiStripMetadata($payload),
            default => $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'unknown_op'),
        };
    }

    /**
     * @return array{status: int, payload: string}
     */
    private function handleAcReplace(string $payload): array
    {
        $spec = json_decode($payload, true);
        if (!is_array($spec) || !isset($spec['text']) || !is_string($spec['text']) || !isset($spec['replacements']) || !is_array($spec['replacements'])) {
            return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_ac_replace_payload');
        }

        $pairs = [];
        foreach ($spec['replacements'] as $needle => $replacement) {
            if (!is_string($needle) || $needle === '' || !is_string($replacement)) {
                return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_ac_replace_entry');
            }
            $pairs[$needle] = $replacement;
        }

        return [
            'status' => ProcRustgFrameCodec::STATUS_OK,
            'payload' => json_encode(
                ['ok' => true, 'result' => $pairs === [] ? $spec['text'] : strtr($spec['text'], $pairs)],
                JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR
            ),
        ];
    }

    /**
     * @return array{status: int, payload: string}
     */
    private function handleNoise2d(string $payload): array
    {
        $spec = json_decode($payload, true);
        if (
            !is_array($spec)
            || !isset($spec['seed'], $spec['x'], $spec['y'])
            || !is_int($spec['seed'])
            || (!is_int($spec['x']) && !is_float($spec['x']))
            || (!is_int($spec['y']) && !is_float($spec['y']))
        ) {
            return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_noise_payload');
        }

        $scale = 1.0;
        if (isset($spec['scale'])) {
            if ((!is_int($spec['scale']) && !is_float($spec['scale'])) || (float) $spec['scale'] <= 0.0) {
                return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_noise_scale');
            }
            $scale = (float) $spec['scale'];
        }

        $x = (float) $spec['x'] * $scale;
        $y = (float) $spec['y'] * $scale;
        $value = self::valueNoise2d($spec['seed'], $x, $y);

        return [
            'status' => ProcRustgFrameCodec::STATUS_OK,
            'payload' => json_encode(['ok' => true, 'value' => $value], JSON_THROW_ON_ERROR),
        ];
    }

    /**
     * Generates a full width x height 2D value-noise grid in one request with cached lattice hashes.
     *
     * @return array{status: int, payload: string}
     */
    private function handleNoise2dBatch(string $payload): array
    {
        $spec = json_decode($payload, true);
        if (
            !is_array($spec)
            || !isset($spec['seed'], $spec['width'], $spec['height'])
            || !is_int($spec['seed'])
            || !is_int($spec['width'])
            || !is_int($spec['height'])
        ) {
            return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_noise_batch_payload');
        }

        $width = $spec['width'];
        $height = $spec['height'];
        if ($width < 1 || $height < 1 || $width > 1024 || $height > 1024 || ($width * $height) > 262_144) {
            return $this->error(ProcRustgFrameCodec::STATUS_ERR_LIMIT, 'invalid_noise_batch_dimensions');
        }

        $startX = 0.0;
        if (isset($spec['x'])) {
            if (!is_int($spec['x']) && !is_float($spec['x'])) {
                return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_noise_batch_origin');
            }
            $startX = (float) $spec['x'];
        }

        $startY = 0.0;
        if (isset($spec['y'])) {
            if (!is_int($spec['y']) && !is_float($spec['y'])) {
                return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_noise_batch_origin');
            }
            $startY = (float) $spec['y'];
        }

        $scale = 1.0;
        if (isset($spec['scale'])) {
            if ((!is_int($spec['scale']) && !is_float($spec['scale'])) || (float) $spec['scale'] <= 0.0) {
                return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_noise_scale');
            }
            $scale = (float) $spec['scale'];
        }

        $format = isset($spec['format']) && is_string($spec['format']) ? $spec['format'] : 'json';
        if ($format !== 'json' && $format !== 'f32le') {
            return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_noise_batch_format');
        }

        $seed = $spec['seed'];
        $hashCache = [];
        $sampleHash = static function (int $gx, int $gy) use ($seed, &$hashCache): float {
            $key = ($gx << 32) | ($gy & 0xFFFFFFFF);
            $cached = $hashCache[$key] ?? null;
            if ($cached !== null) {
                return $cached;
            }
            $val = self::hashGrid($seed, $gx, $gy);
            $hashCache[$key] = $val;

            return $val;
        };

        $values = [];
        for ($iy = 0; $iy < $height; $iy++) {
            $py = ($startY + $iy) * $scale;
            $y0 = (int) floor($py);
            $yf = $py - $y0;
            $v = $yf * $yf * (3.0 - 2.0 * $yf);
            $y1 = $y0 + 1;

            for ($ix = 0; $ix < $width; $ix++) {
                $px = ($startX + $ix) * $scale;
                $x0 = (int) floor($px);
                $xf = $px - $x0;
                $u = $xf * $xf * (3.0 - 2.0 * $xf);
                $x1 = $x0 + 1;

                $n00 = $sampleHash($x0, $y0);
                $n10 = $sampleHash($x1, $y0);
                $n01 = $sampleHash($x0, $y1);
                $n11 = $sampleHash($x1, $y1);

                $nx0 = $n00 + ($n10 - $n00) * $u;
                $nx1 = $n01 + ($n11 - $n01) * $u;
                $values[] = $nx0 + ($nx1 - $nx0) * $v;
            }
        }

        if ($format === 'f32le') {
            return [
                'status' => ProcRustgFrameCodec::STATUS_OK,
                'payload' => pack('VV', $width, $height) . pack('g*', ...$values),
            ];
        }

        return [
            'status' => ProcRustgFrameCodec::STATUS_OK,
            'payload' => json_encode([
                'ok' => true,
                'width' => $width,
                'height' => $height,
                'values' => $values,
            ], JSON_THROW_ON_ERROR),
        ];
    }

    /**
     * @return array{status: int, payload: string}
     */
    private function handleDmiStripMetadata(string $payload): array
    {
        if (strlen($payload) < 8 || substr($payload, 0, 8) !== self::PNG_SIGNATURE) {
            return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'invalid_png_signature');
        }

        $out = self::PNG_SIGNATURE;
        $pos = 8;
        $total = strlen($payload);
        $sawIend = false;

        while ($pos < $total) {
            if ($pos + 12 > $total) {
                return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'truncated_png_chunk');
            }
            /** @var array{len: int} $head */
            $head = unpack('Nlen', substr($payload, $pos, 4));
            $chunkLen = $head['len'];
            $chunkType = substr($payload, $pos + 4, 4);
            $chunkTotal = 12 + $chunkLen;
            if ($pos + $chunkTotal > $total) {
                return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'truncated_png_chunk_data');
            }

            $chunkData = substr($payload, $pos + 8, $chunkLen);
            $keep = true;

            if (in_array($chunkType, self::STRIP_CHUNKS, true)) {
                $keep = false;
            } elseif ($chunkType === 'zTXt') {
                $nul = strpos($chunkData, "\0");
                $keyword = $nul === false ? '' : substr($chunkData, 0, $nul);
                // Preserve BYOND DMI state metadata stored in zTXt Description.
                $keep = ($keyword === 'Description');
            }

            if ($keep) {
                $out .= substr($payload, $pos, $chunkTotal);
            }

            $pos += $chunkTotal;
            if ($chunkType === 'IEND') {
                $sawIend = true;
                break;
            }
        }

        if (!$sawIend) {
            return $this->error(ProcRustgFrameCodec::STATUS_ERR_INVALID, 'missing_png_iend');
        }

        return [
            'status' => ProcRustgFrameCodec::STATUS_OK,
            'payload' => $out,
        ];
    }

    private static function valueNoise2d(int $seed, float $x, float $y): float
    {
        $x0 = (int) floor($x);
        $y0 = (int) floor($y);
        $xf = $x - $x0;
        $yf = $y - $y0;

        $u = $xf * $xf * (3.0 - 2.0 * $xf);
        $v = $yf * $yf * (3.0 - 2.0 * $yf);

        $n00 = self::hashGrid($seed, $x0, $y0);
        $n10 = self::hashGrid($seed, $x0 + 1, $y0);
        $n01 = self::hashGrid($seed, $x0, $y0 + 1);
        $n11 = self::hashGrid($seed, $x0 + 1, $y0 + 1);

        $nx0 = $n00 + ($n10 - $n00) * $u;
        $nx1 = $n01 + ($n11 - $n01) * $u;

        return $nx0 + ($nx1 - $nx0) * $v;
    }

    private static function hashGrid(int $seed, int $x, int $y): float
    {
        $digest = hash('sha256', pack('qVV', $seed, $x & 0xFFFFFFFF, $y & 0xFFFFFFFF), true);
        /** @var array{v: int} $u */
        $u = unpack('Nv', substr($digest, 0, 4));

        return $u['v'] / 4294967295.0;
    }

    /**
     * @return array{status: int, payload: string}
     */
    private function error(int $status, string $code): array
    {
        return [
            'status' => $status,
            'payload' => json_encode(['ok' => false, 'error' => $code], JSON_THROW_ON_ERROR),
        ];
    }
}
