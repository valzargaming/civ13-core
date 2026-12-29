<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\WorldState;

use Civ13Core\Sidecars\InvalidRequestException;

final class AppearanceTable
{
    /** @var array<string, int> */
    private array $iconIds = [];
    /** @var list<array{id: int, source: string}> */
    private array $icons = [];

    /** @var array<string, int> */
    private array $appearanceIds = [];
    /** @var list<array{id: int, icon: int, icon_state: string, dir: int, layer: float, plane: int, color: ?string, alpha: int}> */
    private array $appearances = [];

    public function internIcon(string $source): int
    {
        if (isset($this->iconIds[$source])) {
            return $this->iconIds[$source];
        }
        $id = count($this->icons) + 1;
        $this->iconIds[$source] = $id;
        $this->icons[] = ['id' => $id, 'source' => $source];

        return $id;
    }

    public function internAppearance(
        int $iconId,
        string $iconState,
        int $dir = 2,
        float $layer = 2.0,
        int $plane = 0,
        ?string $color = null,
        int $alpha = 255,
    ): int {
        $key = $color === null
            ? "{$iconId}\0{$dir}\0{$layer}\0{$plane}\0{$alpha}\0-\0{$iconState}"
            : "{$iconId}\0{$dir}\0{$layer}\0{$plane}\0{$alpha}\0" . strlen($color) . "\0{$color}\0{$iconState}";
        if (isset($this->appearanceIds[$key])) {
            return $this->appearanceIds[$key];
        }
        $id = count($this->appearances) + 1;
        $this->appearanceIds[$key] = $id;
        $this->appearances[] = [
            'id' => $id,
            'icon' => $iconId,
            'icon_state' => $iconState,
            'dir' => $dir,
            'layer' => $layer,
            'plane' => $plane,
            'color' => $color,
            'alpha' => $alpha,
        ];

        return $id;
    }

    /**
     * @return list<array{id: int, source: string}>
     */
    public function iconsSince(int $lastIconId): array
    {
        if ($lastIconId <= 0) {
            return $this->icons;
        }
        if ($lastIconId >= count($this->icons)) {
            return [];
        }

        return array_slice($this->icons, $lastIconId);
    }

    /**
     * @return list<array{id: int, icon: int, icon_state: string, dir: int, layer: float, plane: int, color: ?string, alpha: int}>
     */
    public function appearancesSince(int $lastAppearanceId): array
    {
        if ($lastAppearanceId <= 0) {
            return $this->appearances;
        }
        if ($lastAppearanceId >= count($this->appearances)) {
            return [];
        }

        return array_slice($this->appearances, $lastAppearanceId);
    }

    public function iconCount(): int
    {
        return count($this->icons);
    }

    public function appearanceCount(): int
    {
        return count($this->appearances);
    }

    public function encode(): string
    {
        return json_encode([
            'icons' => $this->icons,
            'appearances' => $this->appearances,
        ], JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    }

    public static function decode(string $bytes): self
    {
        $data = json_decode($bytes, true);
        if (!is_array($data) || !isset($data['icons'], $data['appearances']) || !is_array($data['icons']) || !is_array($data['appearances'])) {
            throw new InvalidRequestException('Invalid AppearanceTable payload.');
        }

        $table = new self();
        foreach ($data['icons'] as $icon) {
            if (!is_array($icon) || !isset($icon['source']) || !is_string($icon['source'])) {
                throw new InvalidRequestException('Invalid icon entry in AppearanceTable.');
            }
            $table->internIcon($icon['source']);
        }
        foreach ($data['appearances'] as $app) {
            if (!is_array($app) || !isset($app['icon'], $app['icon_state'])) {
                throw new InvalidRequestException('Invalid appearance entry in AppearanceTable.');
            }
            $table->internAppearance(
                (int) $app['icon'],
                (string) $app['icon_state'],
                (int) ($app['dir'] ?? 2),
                (float) ($app['layer'] ?? 2.0),
                (int) ($app['plane'] ?? 0),
                isset($app['color']) && is_string($app['color']) ? $app['color'] : null,
                (int) ($app['alpha'] ?? 255),
            );
        }

        return $table;
    }
}
