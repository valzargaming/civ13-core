<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\DmVm;

use Civ13Core\Sidecars\InvalidRequestException;

final class SignalTable
{
    /** @var array<string, list<int>> "targetRef:signal" => ordered proc IDs */
    private array $bindings = [];

    public function register(int $targetRef, string $signal, int $procId): void
    {
        $key = "{$targetRef}:{$signal}";
        $list = $this->bindings[$key] ?? [];
        if (!in_array($procId, $list, true)) {
            $list[] = $procId;
            $this->bindings[$key] = $list;
        }
    }

    public function unregister(int $targetRef, string $signal, int $procId): void
    {
        $key = "{$targetRef}:{$signal}";
        if (!isset($this->bindings[$key])) {
            return;
        }
        $filtered = array_values(array_filter(
            $this->bindings[$key],
            static fn (int $id): bool => $id !== $procId
        ));
        if ($filtered === []) {
            unset($this->bindings[$key]);
        } else {
            $this->bindings[$key] = $filtered;
        }
    }

    /**
     * @return list<int>
     */
    public function handlersFor(int $targetRef, string $signal): array
    {
        return $this->bindings["{$targetRef}:{$signal}"] ?? [];
    }

    public function encode(): string
    {
        ksort($this->bindings, SORT_STRING);

        return json_encode($this->bindings, JSON_THROW_ON_ERROR);
    }

    public static function decode(string $bytes): self
    {
        $data = json_decode($bytes, true);
        if (!is_array($data)) {
            throw new InvalidRequestException('Invalid SignalTable payload.');
        }

        $table = new self();
        foreach ($data as $key => $procIds) {
            if (!is_string($key) || !is_array($procIds)) {
                throw new InvalidRequestException('Invalid SignalTable entry.');
            }
            $table->bindings[$key] = array_values(array_map('intval', $procIds));
        }

        return $table;
    }
}
