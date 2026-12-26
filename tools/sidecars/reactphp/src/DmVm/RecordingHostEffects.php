<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use Civ13Core\Sidecars\InvalidRequestException;

final class RecordingHostEffects implements HostEffectsInterface
{
    /** @var list<array{audience: int, message: string}> */
    public array $chatLog = [];

    private int $nextId = 1;

    /** @var array<int, array{id: int, kind: string, payload: array<string, mixed>, status: 'pending'|'ready', result: ?array<string, mixed>}> */
    private array $effects = [];

    public function emitChat(int $audienceRef, string $message): void
    {
        $this->chatLog[] = ['audience' => $audienceRef, 'message' => $message];
    }

    public function submitEffect(string $kind, array $payload): int
    {
        $id = $this->nextId++;
        $this->effects[$id] = [
            'id' => $id,
            'kind' => $kind,
            'payload' => $payload,
            'status' => 'pending',
            'result' => null,
        ];

        return $id;
    }

    /**
     * @param array<string, mixed> $result
     */
    public function completeEffect(int $effectId, array $result): void
    {
        if (!isset($this->effects[$effectId])) {
            throw new InvalidRequestException("Unknown effect ID: {$effectId}");
        }
        $this->effects[$effectId]['status'] = 'ready';
        $this->effects[$effectId]['result'] = $result;
    }

    public function pollEffect(int $effectId): ?array
    {
        $entry = $this->effects[$effectId] ?? null;
        if ($entry === null || $entry['status'] !== 'ready') {
            return null;
        }

        return $entry['result'];
    }

    /**
     * Deterministically resolves all pending external effects of the given kind for sandboxed playtest clones.
     */
    public function stubPendingForPlaytest(string $kind = 'http'): int
    {
        $stubbed = 0;
        foreach ($this->effects as $id => $entry) {
            if ($entry['status'] === 'pending' && $entry['kind'] === $kind) {
                $this->effects[$id]['status'] = 'ready';
                $this->effects[$id]['result'] = ['ok' => false, 'error' => 'playtest_stubbed'];
                $stubbed++;
            }
        }

        return $stubbed;
    }

    /**
     * @return array<int, array{id: int, kind: string, payload: array<string, mixed>, status: 'pending'|'ready', result: ?array<string, mixed>}>
     */
    public function allEffects(): array
    {
        return $this->effects;
    }

    public function exportState(): string
    {
        return json_encode([
            'next_id' => $this->nextId,
            'chat_log' => $this->chatLog,
            'effects' => $this->effects,
        ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    public function importState(string $bytes): void
    {
        $data = json_decode($bytes, true);
        if (!is_array($data) || !isset($data['next_id'], $data['chat_log'], $data['effects'])) {
            throw new InvalidRequestException('Invalid HostEffects payload.');
        }

        $this->nextId = (int) $data['next_id'];
        $this->chatLog = is_array($data['chat_log']) ? array_values($data['chat_log']) : [];
        $this->effects = [];
        foreach ($data['effects'] as $id => $entry) {
            $eid = (int) $id;
            $this->effects[$eid] = [
                'id' => $eid,
                'kind' => (string) $entry['kind'],
                'payload' => is_array($entry['payload'] ?? null) ? $entry['payload'] : [],
                'status' => ($entry['status'] ?? 'pending') === 'ready' ? 'ready' : 'pending',
                'result' => is_array($entry['result'] ?? null) ? $entry['result'] : null,
            ];
        }
    }
}
