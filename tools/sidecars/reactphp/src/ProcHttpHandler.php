<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use React\Promise\PromiseInterface;
use Throwable;

final class ProcHttpHandler
{
    private const ALLOWED_METHODS = ['GET', 'POST', 'PUT', 'DELETE', 'PATCH', 'HEAD'];
    private const ALLOWED_SCHEMES = ['http', 'https'];

    /** @var (callable(string, string, array<string, string>, string, int): (PromiseInterface|array<string, mixed>))|null */
    private $transport;

    /**
     * @param 'sink'|'live' $mode
     * @param (callable(string, string, array<string, string>, string, int): (PromiseInterface|array<string, mixed>))|null $transport
     */
    public function __construct(
        private readonly string $token,
        private readonly string $mode = 'sink',
        private readonly ?string $outboxPath = null,
        ?callable $transport = null,
        private readonly int $maxPayloadBytes = Security::DEFAULT_MAX_PAYLOAD_BYTES,
    ) {
        if (strlen($this->token) < Security::MIN_TOKEN_LENGTH) {
            throw new SidecarConfigException(
                sprintf('Token must be at least %d characters.', Security::MIN_TOKEN_LENGTH)
            );
        }
        if ($this->mode !== 'sink' && $this->mode !== 'live') {
            throw new SidecarConfigException("Invalid mode '{$this->mode}'; expected 'sink' or 'live'.");
        }
        if ($this->outboxPath !== null) {
            Security::rejectSymlinks($this->outboxPath, false);
        }
        if ($this->maxPayloadBytes < 1 || $this->maxPayloadBytes > Security::HARD_MAX_PAYLOAD_BYTES) {
            throw new SidecarConfigException(
                sprintf('maxPayloadBytes must be between 1 and %d.', Security::HARD_MAX_PAYLOAD_BYTES)
            );
        }
        $this->transport = $transport;
    }

    public function __invoke(ServerRequestInterface $request): ResponseInterface|PromiseInterface
    {
        $serverParams = $request->getServerParams();
        $remoteAddr = isset($serverParams['REMOTE_ADDR']) && is_string($serverParams['REMOTE_ADDR'])
            ? $serverParams['REMOTE_ADDR']
            : null;
        if (!Security::isLoopbackPeer($remoteAddr)) {
            return Security::jsonResponse(403, ['ok' => false, 'error' => 'forbidden']);
        }

        $method = strtoupper($request->getMethod());
        $path = $request->getUri()->getPath();

        if ($path === '/health') {
            if ($method !== 'GET') {
                return Security::jsonResponse(405, ['ok' => false, 'error' => 'method_not_allowed']);
            }

            return Security::jsonResponse(200, [
                'ok' => true,
                'service' => 'core_proc_http',
                'mode' => $this->mode,
            ]);
        }

        if ($path !== '/request') {
            return Security::jsonResponse(404, ['ok' => false, 'error' => 'not_found']);
        }
        if ($method !== 'POST') {
            return Security::jsonResponse(405, ['ok' => false, 'error' => 'method_not_allowed']);
        }

        $provided = $request->getHeaderLine('X-Service-Token');
        if (!Security::tokensEqual($provided, $this->token)) {
            return Security::jsonResponse(401, ['ok' => false, 'error' => 'unauthorized']);
        }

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

        $rawBody = (string) $request->getBody();
        if (strlen($rawBody) > $this->maxPayloadBytes) {
            return Security::jsonResponse(413, ['ok' => false, 'error' => 'payload_too_large']);
        }
        if (strlen($rawBody) !== $declaredLength) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_content_length']);
        }

        $spec = json_decode($rawBody, true);
        if (!is_array($spec)) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_json']);
        }

        $reqMethod = isset($spec['method']) && is_string($spec['method']) ? strtoupper($spec['method']) : '';
        if (!in_array($reqMethod, self::ALLOWED_METHODS, true)) {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_method']);
        }

        $url = isset($spec['url']) && is_string($spec['url']) ? $spec['url'] : '';
        $parsedUrl = parse_url($url);
        $scheme = is_array($parsedUrl) && isset($parsedUrl['scheme']) ? strtolower($parsedUrl['scheme']) : '';
        $host = is_array($parsedUrl) && isset($parsedUrl['host']) ? $parsedUrl['host'] : '';
        if (!in_array($scheme, self::ALLOWED_SCHEMES, true) || $host === '') {
            return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_url']);
        }

        $headers = [];
        if (isset($spec['headers'])) {
            if (!is_array($spec['headers'])) {
                return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_headers']);
            }
            foreach ($spec['headers'] as $name => $value) {
                if (!is_string($name) || (!is_string($value) && !is_int($value) && !is_float($value))) {
                    return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_headers']);
                }
                $headers[$name] = (string) $value;
            }
        }

        $reqBody = '';
        if (isset($spec['body'])) {
            if (!is_string($spec['body'])) {
                return Security::jsonResponse(400, ['ok' => false, 'error' => 'invalid_body']);
            }
            $reqBody = $spec['body'];
        }

        $timeoutMs = isset($spec['timeout_ms']) && is_int($spec['timeout_ms']) && $spec['timeout_ms'] > 0
            ? min($spec['timeout_ms'], 60_000)
            : 10_000;

        if ($this->mode === 'sink') {
            $this->appendOutbox([
                'ts' => time(),
                'method' => $reqMethod,
                'url' => $url,
                'body_bytes' => strlen($reqBody),
            ]);

            return Security::jsonResponse(200, [
                'ok' => true,
                'stubbed' => true,
                'status' => 200,
                'body' => '',
            ]);
        }

        if ($this->transport === null) {
            return Security::jsonResponse(503, ['ok' => false, 'error' => 'transport_unavailable']);
        }

        $result = ($this->transport)($reqMethod, $url, $headers, $reqBody, $timeoutMs);
        if ($result instanceof PromiseInterface) {
            return $result->then(
                static fn (array $reply): ResponseInterface => Security::jsonResponse(200, [
                    'ok' => true,
                    'stubbed' => false,
                    'status' => (int) ($reply['status'] ?? 200),
                    'body' => (string) ($reply['body'] ?? ''),
                ]),
                static fn (Throwable $e): ResponseInterface => Security::jsonResponse(502, [
                    'ok' => false,
                    'error' => 'upstream_error',
                ])
            );
        }

        return Security::jsonResponse(200, [
            'ok' => true,
            'stubbed' => false,
            'status' => (int) ($result['status'] ?? 200),
            'body' => (string) ($result['body'] ?? ''),
        ]);
    }

    /**
     * @param array<string, mixed> $record
     */
    private function appendOutbox(array $record): void
    {
        if ($this->outboxPath === null) {
            return;
        }
        Security::rejectSymlinks($this->outboxPath, false);
        $dir = dirname($this->outboxPath);
        if ($dir !== '' && $dir !== '.' && !is_dir($dir)) {
            if (!mkdir($dir, 0700, true) && !is_dir($dir)) {
                throw new SidecarConfigException("Unable to create outbox directory: {$dir}");
            }
        }
        $line = json_encode($record, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR) . "\n";
        file_put_contents($this->outboxPath, $line, FILE_APPEND | LOCK_EX);
    }
}
