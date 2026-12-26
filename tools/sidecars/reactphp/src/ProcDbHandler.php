<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;

final class ProcDbHandler
{
    public function __construct(
        private readonly SqliteObjectStore $store,
        private readonly string $token,
        private readonly int $maxPayloadBytes = Security::DEFAULT_MAX_PAYLOAD_BYTES,
    ) {
        if (strlen($this->token) < Security::MIN_TOKEN_LENGTH) {
            throw new SidecarConfigException(
                sprintf('Token must be at least %d characters.', Security::MIN_TOKEN_LENGTH)
            );
        }
        if ($this->maxPayloadBytes < 1 || $this->maxPayloadBytes > Security::HARD_MAX_PAYLOAD_BYTES) {
            throw new SidecarConfigException(
                sprintf('maxPayloadBytes must be between 1 and %d.', Security::HARD_MAX_PAYLOAD_BYTES)
            );
        }
    }

    public function __invoke(ServerRequestInterface $request): ResponseInterface
    {
        $serverParams = $request->getServerParams();
        $remoteAddr = isset($serverParams['REMOTE_ADDR']) && is_string($serverParams['REMOTE_ADDR'])
            ? $serverParams['REMOTE_ADDR']
            : null;
        if (!Security::isLoopbackPeer($remoteAddr)) {
            return Security::jsonResponse(403, ['ok' => false, 'error' => 'forbidden']);
        }

        $method = strtoupper($request->getMethod());
        $target = $request->getRequestTarget();
        $path = $request->getUri()->getPath();

        if ($path === '/health') {
            if ($method !== 'GET') {
                return Security::jsonResponse(405, ['ok' => false, 'error' => 'method_not_allowed']);
            }

            return Security::jsonResponse(200, ['ok' => true, 'service' => 'core_proc_db']);
        }

        if (!str_starts_with($target, '/objects/')) {
            return Security::jsonResponse(404, ['ok' => false, 'error' => 'not_found']);
        }

        $provided = $request->getHeaderLine('X-Storage-Token');
        if (!Security::tokensEqual($provided, $this->token)) {
            return Security::jsonResponse(401, ['ok' => false, 'error' => 'unauthorized']);
        }

        $rawSuffix = substr($target, strlen('/objects/'));
        if (str_contains($rawSuffix, '?') || str_contains($rawSuffix, '#')) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_key']);
        }

        $storeKey = rawurldecode($rawSuffix);
        if (!Security::validateStoreKey($storeKey)) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_key']);
        }

        return match ($method) {
            'GET' => $this->handleGet($storeKey),
            'PUT' => $this->handlePut($request, $storeKey),
            'DELETE' => $this->handleDelete($storeKey),
            default => Security::jsonResponse(405, ['ok' => false, 'error' => 'method_not_allowed']),
        };
    }

    private function handleGet(string $storeKey): ResponseInterface
    {
        $payloadJson = $this->store->getObject($storeKey);
        if ($payloadJson === null) {
            return Security::jsonResponse(404, ['ok' => false, 'error' => 'not_found']);
        }

        return Security::jsonResponse(200, [
            'ok' => true,
            'key' => $storeKey,
            'payload_json' => $payloadJson,
        ]);
    }

    private function handlePut(ServerRequestInterface $request, string $storeKey): ResponseInterface
    {
        $rawContentLength = $request->hasHeader('Content-Length')
            ? $request->getHeaderLine('Content-Length')
            : null;
        try {
            $declaredLength = Security::parseContentLength($rawContentLength, $this->maxPayloadBytes);
        } catch (PayloadTooLargeException) {
            return Security::jsonResponse(413, ['ok' => false, 'error' => 'payload_too_large']);
        } catch (InvalidRequestException) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_content_length']);
        }

        $body = (string) $request->getBody();
        if (strlen($body) > $this->maxPayloadBytes) {
            return Security::jsonResponse(413, ['ok' => false, 'error' => 'payload_too_large']);
        }
        if (strlen($body) !== $declaredLength) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_content_length']);
        }
        if (!json_validate($body)) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_json']);
        }

        $this->store->putObject($storeKey, $body);

        return Security::jsonResponse(200, [
            'ok' => true,
            'key' => $storeKey,
            'bytes' => strlen($body),
        ]);
    }

    private function handleDelete(string $storeKey): ResponseInterface
    {
        $deleted = $this->store->deleteObject($storeKey);

        return Security::jsonResponse(200, [
            'ok' => true,
            'deleted' => $deleted,
        ]);
    }
}
