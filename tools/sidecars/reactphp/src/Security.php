<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

use React\Http\Message\Response;

final class Security
{
    public const LOOPBACK_HOST = '127.0.0.1';
    public const DEFAULT_MAX_PAYLOAD_BYTES = 131_072;
    public const HARD_MAX_PAYLOAD_BYTES = 4_194_304;
    public const MIN_TOKEN_LENGTH = 32;
    public const MAX_TOKEN_FILE_BYTES = 4_096;
    public const KEY_MAX_LENGTH = 128;

    private const KEY_REGEX = '/\A[a-z0-9_.\/-]{1,128}\z/';
    private const CONTENT_LENGTH_REGEX = '/\A[0-9]+\z/';

    public static function isLoopbackPeer(?string $ip): bool
    {
        return $ip === self::LOOPBACK_HOST;
    }

    public static function validateStoreKey(string $key): bool
    {
        if ($key === '' || strlen($key) > self::KEY_MAX_LENGTH) {
            return false;
        }
        if ($key[0] === '/') {
            return false;
        }
        if (str_contains($key, '..') || str_contains($key, '\\')) {
            return false;
        }

        return preg_match(self::KEY_REGEX, $key) === 1;
    }

    public static function rejectSymlinks(string $path, bool $checkWalSidecars = false): string
    {
        if ($path === '' || str_contains($path, "\0")) {
            throw new SidecarConfigException('Filesystem path must not be empty or contain NUL bytes.');
        }
        if ($path === ':memory:' || str_starts_with($path, 'file:')) {
            throw new SidecarConfigException('Database path must be a regular filesystem path.');
        }

        $normalized = str_replace('\\', '/', $path);
        $cur = rtrim($normalized, '/');
        if ($cur === '') {
            $cur = $normalized;
        }

        while ($cur !== '') {
            clearstatcache(true, $cur);
            if (is_link($cur)) {
                throw new SidecarConfigException("Refusing symlink path component: {$cur}");
            }
            $parent = dirname($cur);
            if ($parent === $cur || $parent === '.') {
                break;
            }
            $cur = $parent;
        }

        if ($checkWalSidecars) {
            foreach (['-wal', '-shm', '-journal'] as $suffix) {
                $sidecar = $path . $suffix;
                clearstatcache(true, $sidecar);
                if (is_link($sidecar)) {
                    throw new SidecarConfigException("Refusing symlinked SQLite sidecar: {$sidecar}");
                }
            }
        }

        return $path;
    }

    public static function readTokenFile(string $path): string
    {
        self::rejectSymlinks($path, false);

        clearstatcache(true, $path);
        if (!is_file($path)) {
            throw new SidecarConfigException('Token file must be an existing regular file.');
        }
        $size = filesize($path);
        if ($size === false || $size > self::MAX_TOKEN_FILE_BYTES) {
            throw new SidecarConfigException('Token file exceeds maximum allowed size.');
        }

        $raw = file_get_contents($path, false, null, 0, self::MAX_TOKEN_FILE_BYTES + 1);
        if ($raw === false || strlen($raw) > self::MAX_TOKEN_FILE_BYTES) {
            throw new SidecarConfigException('Unable to read token file safely.');
        }

        $token = trim($raw);
        if (strlen($token) < self::MIN_TOKEN_LENGTH) {
            throw new SidecarConfigException(
                sprintf('Token must be at least %d characters.', self::MIN_TOKEN_LENGTH)
            );
        }

        return $token;
    }

    public static function tokensEqual(string $provided, string $expected): bool
    {
        if ($provided === '' || $expected === '') {
            return false;
        }

        return hash_equals($expected, $provided);
    }

    public static function parseContentLength(?string $raw, int $maxBytes): int
    {
        if ($raw === null) {
            throw new InvalidRequestException('Missing Content-Length header.');
        }
        $trimmed = trim($raw);
        if (preg_match(self::CONTENT_LENGTH_REGEX, $trimmed) !== 1) {
            throw new InvalidRequestException('Invalid Content-Length header.');
        }

        $length = (int) $trimmed;
        if ($length > $maxBytes) {
            throw new PayloadTooLargeException('Payload exceeds maximum allowed size.');
        }

        return $length;
    }

    /**
     * @param array<string, mixed> $body
     */
    public static function jsonResponse(int $status, array $body): Response
    {
        $encoded = json_encode($body, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);

        return new Response(
            $status,
            [
                'Content-Type' => 'application/json; charset=utf-8',
                'Cache-Control' => 'no-store',
                'Content-Length' => (string) strlen($encoded),
            ],
            $encoded
        );
    }
}
