<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

interface HostEffectsInterface
{
    public function emitChat(int $audienceRef, string $message): void;

    /**
     * @param array<string, mixed> $payload
     */
    public function submitEffect(string $kind, array $payload): int;

    /**
     * Returns null while pending, or the completed result array when ready.
     *
     * @return array<string, mixed>|null
     */
    public function pollEffect(int $effectId): ?array;

    public function exportState(): string;

    public function importState(string $bytes): void;
}
