<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\PayloadTooLargeException;
use Civ13Core\Sidecars\ProcRustgFrameCodec;
use Civ13Core\Sidecars\ProcRustgWorker;
use PHPUnit\Framework\TestCase;

final class ProcRustgTest extends TestCase
{
    public function testFrameCodecHandlesSplitChunksAndRejectsOversizedHeader(): void
    {
        $codec = new ProcRustgFrameCodec();
        $wire = ProcRustgFrameCodec::encodeFrame(ProcRustgFrameCodec::OP_PING, 42, 'hello');

        self::assertSame([], $codec->feed(substr($wire, 0, 5)));
        $frames = $codec->feed(substr($wire, 5));
        self::assertCount(1, $frames);
        self::assertSame(ProcRustgFrameCodec::OP_PING, $frames[0]['code']);
        self::assertSame(42, $frames[0]['req_id']);
        self::assertSame('hello', $frames[0]['payload']);

        $tooBigHeader = pack('V', ProcRustgFrameCodec::MAX_FRAME_BYTES + 1);
        $this->expectException(PayloadTooLargeException::class);
        $codec->feed($tooBigHeader);
    }

    public function testFrameCodecRejectsTinyHeader(): void
    {
        $codec = new ProcRustgFrameCodec();
        $this->expectException(InvalidRequestException::class);
        $codec->feed(pack('V', 3));
    }

    public function testWorkerOpsPingAcReplaceAndNoise(): void
    {
        $worker = new ProcRustgWorker();

        $ping = $worker->handle(ProcRustgFrameCodec::OP_PING, 1, '');
        self::assertSame(ProcRustgFrameCodec::STATUS_OK, $ping['status']);
        self::assertSame('pong', $ping['payload']);

        $ac = $worker->handle(
            ProcRustgFrameCodec::OP_AC_REPLACE,
            2,
            json_encode(['text' => 'alpha beta gamma', 'replacements' => ['alpha' => 'OMEGA', 'gamma' => 'ZETA']], JSON_THROW_ON_ERROR)
        );
        self::assertSame(ProcRustgFrameCodec::STATUS_OK, $ac['status']);
        self::assertSame(['ok' => true, 'result' => 'OMEGA beta ZETA'], json_decode($ac['payload'], true));

        $noiseInput = json_encode(['seed' => 1337, 'x' => 12.5, 'y' => 7.25, 'scale' => 0.1], JSON_THROW_ON_ERROR);
        $n1 = $worker->handle(ProcRustgFrameCodec::OP_NOISE_2D, 3, $noiseInput);
        $n2 = $worker->handle(ProcRustgFrameCodec::OP_NOISE_2D, 4, $noiseInput);
        self::assertSame(ProcRustgFrameCodec::STATUS_OK, $n1['status']);
        self::assertSame($n1['payload'], $n2['payload']);
        $val = json_decode($n1['payload'], true)['value'];
        self::assertGreaterThanOrEqual(0.0, $val);
        self::assertLessThanOrEqual(1.0, $val);

        $bad = $worker->handle(0x7F, 5, '');
        self::assertSame(ProcRustgFrameCodec::STATUS_ERR_INVALID, $bad['status']);
    }

    public function testDmiStripMetadataPreservesDescriptionAndRemovesTextAndTime(): void
    {
        $worker = new ProcRustgWorker();
        $png = "\x89PNG\r\n\x1a\n"
            . self::pngChunk('IHDR', pack('NNCCCCC', 1, 1, 8, 6, 0, 0, 0))
            . self::pngChunk('tEXt', "Comment\0secret")
            . self::pngChunk('tIME', "\x07\xea\x01\x01\x00\x00\x00")
            . self::pngChunk('zTXt', "Description\0\0" . gzcompress('version = 4.0'))
            . self::pngChunk('zTXt', "Author\0\0" . gzcompress('drop-me'))
            . self::pngChunk('IDAT', gzcompress("\0\0\0\0\0"))
            . self::pngChunk('IEND', '');

        $res = $worker->handle(ProcRustgFrameCodec::OP_DMI_STRIP_METADATA, 6, $png);
        self::assertSame(ProcRustgFrameCodec::STATUS_OK, $res['status']);
        self::assertStringContainsString('IHDR', $res['payload']);
        self::assertStringContainsString('IDAT', $res['payload']);
        self::assertStringContainsString('IEND', $res['payload']);
        self::assertStringContainsString("Description\0", $res['payload']);
        self::assertStringNotContainsString('tEXt', $res['payload']);
        self::assertStringNotContainsString('tIME', $res['payload']);
        self::assertStringNotContainsString("Author\0", $res['payload']);
    }

    private static function pngChunk(string $type, string $data): string
    {
        return pack('N', strlen($data)) . $type . $data . pack('N', crc32($type . $data));
    }
}
