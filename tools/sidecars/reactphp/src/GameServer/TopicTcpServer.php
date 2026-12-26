<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\GameServer;

use Civ13Core\Sidecars\InvalidRequestException;
use Civ13Core\Sidecars\NetProto\TopicCodec;
use Civ13Core\Sidecars\Security;
use Civ13Core\Sidecars\SidecarConfigException;
use React\EventLoop\LoopInterface;
use React\Socket\ConnectionInterface;
use React\Socket\SocketServer;

final class TopicTcpServer
{
    private const MAX_PACKET_BYTES = 65_539; // 4-byte header + 65535-byte body

    private SocketServer $socket;

    public function __construct(
        private readonly GameServer $gameServer,
        private readonly string $agentToken,
        string $host = Security::LOOPBACK_HOST,
        int $port = 0,
        ?LoopInterface $loop = null,
    ) {
        if ($host !== Security::LOOPBACK_HOST) {
            throw new SidecarConfigException("Refusing non-loopback TopicTcpServer bind host: {$host}");
        }
        if (strlen($this->agentToken) < Security::MIN_TOKEN_LENGTH) {
            throw new SidecarConfigException(
                sprintf('Agent token must be at least %d characters.', Security::MIN_TOKEN_LENGTH)
            );
        }

        $this->socket = new SocketServer("{$host}:{$port}", [], $loop);
        $this->socket->on('connection', function (ConnectionInterface $conn): void {
            $remote = $conn->getRemoteAddress();
            $peerIp = is_string($remote) ? (string) parse_url($remote, PHP_URL_HOST) : null;
            if (!Security::isLoopbackPeer($peerIp)) {
                $conn->end(TopicCodec::encodeStringReply('{"ok":false,"error":"forbidden"}'));
                return;
            }

            $buffer = '';
            $conn->on('data', function (string $chunk) use ($conn, &$buffer): void {
                $buffer .= $chunk;
                while (strlen($buffer) >= 4) {
                    if (substr($buffer, 0, 2) !== TopicCodec::MAGIC) {
                        $conn->end(TopicCodec::encodeStringReply('{"ok":false,"error":"invalid_packet"}'));
                        return;
                    }
                    /** @var array{len: int} $hdr */
                    $hdr = unpack('nlen', substr($buffer, 2, 2));
                    $wireLen = 4 + $hdr['len'];
                    if ($wireLen > self::MAX_PACKET_BYTES) {
                        $conn->end(TopicCodec::encodeStringReply('{"ok":false,"error":"packet_too_large"}'));
                        return;
                    }
                    if (strlen($buffer) < $wireLen) {
                        break;
                    }

                    $packet = substr($buffer, 0, $wireLen);
                    $buffer = substr($buffer, $wireLen);
                    try {
                        $query = TopicCodec::decodeRequest($packet);
                        $reply = $this->gameServer->handleTopicQuery($query, $this->agentToken);
                    } catch (InvalidRequestException) {
                        $reply = '{"ok":false,"error":"invalid_packet"}';
                    }
                    $conn->write(TopicCodec::encodeStringReply($reply));
                }
            });
        });
    }

    public function address(): string
    {
        return (string) $this->socket->getAddress();
    }

    public function close(): void
    {
        $this->socket->close();
    }
}
