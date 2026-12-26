<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\NetProto\ActivityFrameBuilder;
use Civ13Core\Sidecars\NetProto\TopicCodec;
use Civ13Core\Sidecars\NetProto\WsFrameCodec;
use Civ13Core\Sidecars\PayloadTooLargeException;
use Civ13Core\Sidecars\WorldState\AppearanceTable;
use Civ13Core\Sidecars\WorldState\EntityArena;
use Civ13Core\Sidecars\WorldState\TurfGrid;
use PHPUnit\Framework\TestCase;

final class NetProtoTest extends TestCase
{
    public function testTopicCodecRoundTripsAndRejectsBadPackets(): void
    {
        $reqWire = TopicCodec::encodeRequest('status=1&swift=1');
        self::assertSame('status=1&swift=1', TopicCodec::decodeRequest($reqWire));

        $strWire = TopicCodec::encodeStringReply('{"ok":1}');
        self::assertSame(['type' => 'string', 'value' => '{"ok":1}'], TopicCodec::decodeReply($strWire));

        $floatWire = TopicCodec::encodeFloatReply(12.5);
        $decodedFloat = TopicCodec::decodeReply($floatWire);
        self::assertSame('float', $decodedFloat['type']);
        self::assertEqualsWithDelta(12.5, $decodedFloat['value'], 0.0001);

        $this->expectException(InvalidRequestException::class);
        TopicCodec::decodeRequest("\x00\x84\x00\x06\x00\x00\x00\x00\x00\x00");
    }

    public function testActivityFrameBuilderEmitsFullBaseThenMinimalDeltas(): void
    {
        $apps = new AppearanceTable();
        $appFloor = $apps->internAppearance($apps->internIcon('icons/floors.dmi'), 'plating');
        $appA = $apps->internAppearance($apps->internIcon('icons/a.dmi'), 'idle');

        $turfs = new TurfGrid(20, 20, 1);
        $turfs->setTurf(5, 5, 1, 1, $appFloor, 0, 1);

        $entities = new EntityArena();
        $mob = $entities->spawn(10, 5, 5, 1, $appA, 0, [], 1);

        $builder = new ActivityFrameBuilder();
        $f1 = $builder->buildFrame($turfs, $entities, $apps, 5, 5, 1, 1, 1);
        self::assertSame(1, $f1['reset']);
        self::assertSame(0, $f1['delta']);
        self::assertCount(2, $f1['icons']);
        self::assertCount(2, $f1['appearances']);
        self::assertCount(9, array_filter($f1['cells'], static fn (array $c): bool => $c[2] === 0));
        self::assertSame([[5, 5, 1, $appA, $mob]], array_values(array_filter($f1['cells'], static fn (array $c): bool => $c[2] === 1)));
        self::assertSame([], $f1['gone']);

        // Unchanged epoch -> empty delta
        $f2 = $builder->buildFrame($turfs, $entities, $apps, 5, 5, 1, 1, 2);
        self::assertSame(0, $f2['reset']);
        self::assertSame(1, $f2['delta']);
        self::assertSame([], $f2['icons']);
        self::assertSame([], $f2['appearances']);
        self::assertSame([], $f2['cells']);
        self::assertSame([], $f2['gone']);

        // Mutate entity appearance and destroy another
        $mob2 = $entities->spawn(10, 6, 5, 1, $appA, 0, [], 3);
        $appB = $apps->internAppearance($apps->internIcon('icons/b.dmi'), 'walk');
        $entities->setAppearance($mob, $appB, 3);
        $entities->destroy($mob2, 3);

        $f3 = $builder->buildFrame($turfs, $entities, $apps, 5, 5, 1, 1, 3);
        self::assertCount(1, $f3['icons']);
        self::assertCount(1, $f3['appearances']);
        self::assertSame([[5, 5, 1, $appB, $mob]], $f3['cells']);
        self::assertSame([$mob2], $f3['gone']);
    }

    public function testWsFrameCodecRfc6455AcceptKeyMaskingSplitChunksAndLimits(): void
    {
        // RFC 6455 Section 1.3 official test vector
        self::assertSame(
            's3pPLMBiTxaQ9kYGzzhZRbK+xOo=',
            WsFrameCodec::computeAcceptKey('dGhlIHNhbXBsZSBub25jZQ==')
        );

        $codec = new WsFrameCodec();
        $shortWire = WsFrameCodec::encodeFrame('ping-test', 0x01, true);
        self::assertSame([], $codec->feed(substr($shortWire, 0, 3)));
        $frames = $codec->feed(substr($shortWire, 3));
        self::assertCount(1, $frames);
        self::assertTrue($frames[0]['fin']);
        self::assertSame(0x01, $frames[0]['opcode']);
        self::assertSame('ping-test', $frames[0]['payload']);

        $medium = str_repeat('K', 300);
        $medWire = WsFrameCodec::encodeFrame($medium, 0x02, true);
        $medFrames = $codec->feed($medWire);
        self::assertCount(1, $medFrames);
        self::assertSame(0x02, $medFrames[0]['opcode']);
        self::assertSame($medium, $medFrames[0]['payload']);

        // Oversized 64-bit length header rejected immediately before buffering payload
        $oversizedHeader = chr(0x82) . chr(0x7F) . pack('J', WsFrameCodec::MAX_FRAME_BYTES + 1);
        $this->expectException(PayloadTooLargeException::class);
        $codec->feed($oversizedHeader);
    }
}
