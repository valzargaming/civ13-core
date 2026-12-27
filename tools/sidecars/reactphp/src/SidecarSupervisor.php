<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars;

use Closure;
use JsonException;
use LogicException;

final class SidecarSupervisor
{
    public const SERVICE_ORDER = [
        'proc-db',
        'proc-http',
        'proc-rustg',
        'game-server',
        'mtgpocket',
    ];

    public const MIN_PORT = 1024;
    public const MAX_PORT = 65535;
    public const DEFAULT_BASE_BACKOFF_MS = 100;
    public const DEFAULT_MAX_BACKOFF_MS = 30_000;
    public const DEFAULT_MAX_CRASHES = 5;
    public const DEFAULT_WINDOW_SEC = 60;
    public const DEFAULT_HEALTH_TIMEOUT_MS = 2_000;

    public const STATE_STOPPED = 'stopped';
    public const STATE_RUNNING = 'running';
    public const STATE_BACKOFF = 'backoff';
    public const STATE_CIRCUIT_OPEN = 'circuit_open';

    private const VALID_HTTP_MODES = ['sink', 'live'];
    private const VALID_RUSTG_TRANSPORTS = ['tcp', 'stdio'];
    private const SERVICE_SCRIPTS = [
        'proc-db' => 'proc-db.php',
        'proc-http' => 'proc-http.php',
        'proc-rustg' => 'proc-rustg.php',
        'game-server' => 'game-server.php',
        'mtgpocket' => 'mtgpocket.php',
    ];

    /** @var array<string, mixed> */
    private array $config;

    private string $binDir;

    /** @var Closure(string, list<string>, array<string, mixed>): mixed|null */
    private ?Closure $processStarter;

    /** @var Closure(string, mixed): void|null */
    private ?Closure $processStopper;

    /** @var Closure(string, mixed): array{running: bool, exit_code: ?int}|null */
    private ?Closure $processPoller;

    /** @var Closure(string, array<string, mixed>): bool|null */
    private ?Closure $healthProbe;

    /** @var Closure(): float */
    private Closure $clock;

    /** @var array<string, mixed> */
    private array $handles = [];

    /**
     * @var array<string, array{
     *     state: string,
     *     consecutive_crashes: int,
     *     crash_timestamps: list<float>,
     *     backoff_ms: int,
     *     next_restart_at: ?float,
     *     last_exit_code: ?int,
     *     healthy: bool,
     *     starts: int
     * }>
     */
    private array $states = [];

    /**
     * @param array<string, mixed> $validatedConfig
     * @param (callable(string, list<string>, array<string, mixed>): mixed)|null $processStarter
     * @param (callable(string, mixed): void)|null $processStopper
     * @param (callable(string, mixed): array{running: bool, exit_code: ?int})|null $processPoller
     * @param (callable(string, array<string, mixed>): bool)|null $healthProbe
     * @param (callable(): float)|null $clock
     */
    private function __construct(
        array $validatedConfig,
        string $binDir,
        ?callable $processStarter = null,
        ?callable $processStopper = null,
        ?callable $processPoller = null,
        ?callable $healthProbe = null,
        ?callable $clock = null
    ) {
        $this->config = $validatedConfig;
        $this->binDir = rtrim($binDir, '/\\');
        $this->processStarter = $processStarter !== null ? Closure::fromCallable($processStarter) : null;
        $this->processStopper = $processStopper !== null ? Closure::fromCallable($processStopper) : null;
        $this->processPoller = $processPoller !== null ? Closure::fromCallable($processPoller) : null;
        $this->healthProbe = $healthProbe !== null ? Closure::fromCallable($healthProbe) : null;
        $this->clock = $clock !== null ? Closure::fromCallable($clock) : static fn (): float => microtime(true);

        foreach (self::SERVICE_ORDER as $name) {
            if (!isset($this->config['services'][$name])) {
                continue;
            }
            $this->states[$name] = [
                'state' => self::STATE_STOPPED,
                'consecutive_crashes' => 0,
                'crash_timestamps' => [],
                'backoff_ms' => 0,
                'next_restart_at' => null,
                'last_exit_code' => null,
                'healthy' => false,
                'starts' => 0,
            ];
        }
    }

    /**
     * @param (callable(string, list<string>, array<string, mixed>): mixed)|null $processStarter
     * @param (callable(string, mixed): void)|null $processStopper
     * @param (callable(string, mixed): array{running: bool, exit_code: ?int})|null $processPoller
     * @param (callable(string, array<string, mixed>): bool)|null $healthProbe
     * @param (callable(): float)|null $clock
     */
    public static function fromConfigFile(
        string $configPath,
        ?string $binDir = null,
        ?callable $processStarter = null,
        ?callable $processStopper = null,
        ?callable $processPoller = null,
        ?callable $healthProbe = null,
        ?callable $clock = null
    ): self {
        Security::rejectSymlinks($configPath, false);

        clearstatcache(true, $configPath);
        if (!is_file($configPath)) {
            throw new SidecarConfigException("Sidecar config file not found: {$configPath}");
        }

        $raw = file_get_contents($configPath);
        if ($raw === false) {
            throw new SidecarConfigException("Unable to read sidecar config file: {$configPath}");
        }

        try {
            $decoded = json_decode($raw, true, 16, JSON_THROW_ON_ERROR);
        } catch (JsonException $e) {
            throw new SidecarConfigException('Invalid JSON in sidecar config: ' . $e->getMessage(), 0, $e);
        }

        if (!is_array($decoded) || array_is_list($decoded)) {
            throw new SidecarConfigException('Sidecar config root must be a JSON object.');
        }

        return self::fromArray(
            $decoded,
            $binDir,
            $processStarter,
            $processStopper,
            $processPoller,
            $healthProbe,
            $clock
        );
    }

    /**
     * @param array<string, mixed> $rawConfig
     * @param (callable(string, list<string>, array<string, mixed>): mixed)|null $processStarter
     * @param (callable(string, mixed): void)|null $processStopper
     * @param (callable(string, mixed): array{running: bool, exit_code: ?int})|null $processPoller
     * @param (callable(string, array<string, mixed>): bool)|null $healthProbe
     * @param (callable(): float)|null $clock
     */
    public static function fromArray(
        array $rawConfig,
        ?string $binDir = null,
        ?callable $processStarter = null,
        ?callable $processStopper = null,
        ?callable $processPoller = null,
        ?callable $healthProbe = null,
        ?callable $clock = null
    ): self {
        $validated = self::validateConfig($rawConfig);
        $resolvedBinDir = $binDir ?? (dirname(__DIR__) . DIRECTORY_SEPARATOR . 'bin');

        return new self(
            $validated,
            $resolvedBinDir,
            $processStarter,
            $processStopper,
            $processPoller,
            $healthProbe,
            $clock
        );
    }

    /**
     * @param array<string, mixed> $raw
     * @return array<string, mixed>
     */
    public static function validateConfig(array $raw): array
    {
        $phpBinary = $raw['php_binary'] ?? 'php';
        if (!is_string($phpBinary) || trim($phpBinary) === '' || str_contains($phpBinary, "\0") || preg_match('/[\r\n]/', $phpBinary) === 1) {
            throw new SidecarConfigException('php_binary must be a non-empty string without control characters.');
        }

        $supervisorRaw = $raw['supervisor'] ?? [];
        if (!is_array($supervisorRaw) || ($supervisorRaw !== [] && array_is_list($supervisorRaw))) {
            throw new SidecarConfigException('supervisor must be an object.');
        }

        $baseBackoffMs = self::requirePositiveInt($supervisorRaw, 'base_backoff_ms', self::DEFAULT_BASE_BACKOFF_MS);
        $maxBackoffMs = self::requirePositiveInt($supervisorRaw, 'max_backoff_ms', self::DEFAULT_MAX_BACKOFF_MS);
        if ($maxBackoffMs < $baseBackoffMs) {
            throw new SidecarConfigException('supervisor.max_backoff_ms must be >= base_backoff_ms.');
        }
        $maxCrashes = self::requirePositiveInt($supervisorRaw, 'max_crashes', self::DEFAULT_MAX_CRASHES);
        $windowSec = self::requirePositiveInt($supervisorRaw, 'window_sec', self::DEFAULT_WINDOW_SEC);
        $healthTimeoutMs = self::requirePositiveInt($supervisorRaw, 'health_timeout_ms', self::DEFAULT_HEALTH_TIMEOUT_MS);

        $servicesRaw = $raw['services'] ?? null;
        if (!is_array($servicesRaw) || $servicesRaw === [] || array_is_list($servicesRaw)) {
            throw new SidecarConfigException('services must be a non-empty object.');
        }

        foreach (array_keys($servicesRaw) as $serviceName) {
            if (!is_string($serviceName) || !in_array($serviceName, self::SERVICE_ORDER, true)) {
                throw new SidecarConfigException('Unknown sidecar service: ' . (string) $serviceName);
            }
        }

        $usedPorts = [];
        $services = [];

        foreach (self::SERVICE_ORDER as $name) {
            if (!array_key_exists($name, $servicesRaw)) {
                continue;
            }
            $entry = $servicesRaw[$name];
            if (!is_array($entry) || ($entry !== [] && array_is_list($entry))) {
                throw new SidecarConfigException("Service '{$name}' configuration must be an object.");
            }

            $enabled = $entry['enabled'] ?? true;
            if (!is_bool($enabled)) {
                throw new SidecarConfigException("Service '{$name}' field 'enabled' must be a boolean.");
            }

            $normalized = match ($name) {
                'proc-db' => self::validateProcDb($entry, $enabled),
                'proc-http' => self::validateProcHttp($entry, $enabled),
                'proc-rustg' => self::validateProcRustg($entry, $enabled),
                'game-server' => self::validateGameServer($entry, $enabled),
                'mtgpocket' => self::validateMtgpocket($entry, $enabled),
            };

            if ($enabled && isset($normalized['port']) && is_int($normalized['port'])) {
                $port = $normalized['port'];
                if (isset($usedPorts[$port])) {
                    throw new SidecarConfigException(
                        "Duplicate port {$port} configured for '{$name}' and '{$usedPorts[$port]}'."
                    );
                }
                $usedPorts[$port] = $name;
            }

            $services[$name] = $normalized;
        }

        return [
            'schema' => is_string($raw['schema'] ?? null) ? $raw['schema'] : 'Civ13Core.sidecars.v1',
            'php_binary' => trim($phpBinary),
            'supervisor' => [
                'base_backoff_ms' => $baseBackoffMs,
                'max_backoff_ms' => $maxBackoffMs,
                'max_crashes' => $maxCrashes,
                'window_sec' => $windowSec,
                'health_timeout_ms' => $healthTimeoutMs,
            ],
            'services' => $services,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    public function getConfig(): array
    {
        return $this->config;
    }

    /**
     * Builds a deterministic, ordered command plan containing only paths (never token contents).
     *
     * @return array{
     *     schema: string,
     *     php_binary: string,
     *     supervisor: array<string, int>,
     *     services: array<string, array<string, mixed>>
     * }
     */
    public function buildCommandPlan(): array
    {
        $php = $this->config['php_binary'];
        $plannedServices = [];

        foreach (self::SERVICE_ORDER as $name) {
            if (!isset($this->config['services'][$name])) {
                continue;
            }
            $svc = $this->config['services'][$name];
            if (!$svc['enabled']) {
                continue;
            }

            $scriptPath = $this->binDir . DIRECTORY_SEPARATOR . self::SERVICE_SCRIPTS[$name];
            $command = match ($name) {
                'proc-db' => $this->buildProcDbArgs($php, $scriptPath, $svc),
                'proc-http' => $this->buildProcHttpArgs($php, $scriptPath, $svc),
                'proc-rustg' => $this->buildProcRustgArgs($php, $scriptPath, $svc),
                'game-server' => $this->buildGameServerArgs($php, $scriptPath, $svc),
                'mtgpocket' => $this->buildMtgpocketArgs($php, $scriptPath, $svc),
            };

            $entry = [
                'name' => $name,
                'script' => $scriptPath,
                'command' => $command,
            ];

            if (isset($svc['host'])) {
                $entry['host'] = $svc['host'];
            }
            if (isset($svc['port'])) {
                $entry['port'] = $svc['port'];
            }
            if (isset($svc['mode'])) {
                $entry['mode'] = $svc['mode'];
            }
            if (isset($svc['transport'])) {
                $entry['transport'] = $svc['transport'];
            }
            if (isset($svc['token_file'])) {
                $entry['token_file'] = $svc['token_file'];
            }
            if (isset($svc['db'])) {
                $entry['db'] = $svc['db'];
            }
            if (isset($svc['outbox'])) {
                $entry['outbox'] = $svc['outbox'];
            }
            if (isset($svc['snapshot_dir'])) {
                $entry['snapshot_dir'] = $svc['snapshot_dir'];
            }
            if (isset($svc['tick_ms'])) {
                $entry['tick_ms'] = $svc['tick_ms'];
            }
            if (isset($svc['entrypoint'])) {
                $entry['entrypoint'] = $svc['entrypoint'];
            }
            if (isset($svc['verifier_url'])) {
                $entry['verifier_url'] = $svc['verifier_url'];
            }

            $plannedServices[$name] = $entry;
        }

        return [
            'schema' => $this->config['schema'],
            'php_binary' => $php,
            'supervisor' => $this->config['supervisor'],
            'services' => $plannedServices,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    public function getServiceState(string $name): array
    {
        $this->assertConfiguredService($name);
        $state = $this->states[$name];

        return [
            'name' => $name,
            'state' => $state['state'],
            'consecutive_crashes' => $state['consecutive_crashes'],
            'crashes_in_window' => count($state['crash_timestamps']),
            'backoff_ms' => $state['backoff_ms'],
            'next_restart_at' => $state['next_restart_at'],
            'last_exit_code' => $state['last_exit_code'],
            'healthy' => $state['healthy'],
            'starts' => $state['starts'],
        ];
    }

    /**
     * @return array<string, array<string, mixed>>
     */
    public function getAllStates(): array
    {
        $out = [];
        foreach (array_keys($this->states) as $name) {
            $out[$name] = $this->getServiceState($name);
        }

        return $out;
    }

    public function startService(string $name, ?float $now = null): bool
    {
        $this->assertConfiguredService($name);
        $svc = $this->config['services'][$name];
        if (!$svc['enabled']) {
            return false;
        }

        if ($this->states[$name]['state'] === self::STATE_CIRCUIT_OPEN) {
            return false;
        }

        if ($this->processStarter === null) {
            throw new LogicException('No process starter adapter configured for SidecarSupervisor.');
        }

        $plan = $this->buildCommandPlan();
        $command = $plan['services'][$name]['command'];
        $handle = ($this->processStarter)($name, $command, $svc);

        $this->handles[$name] = $handle;
        $this->states[$name]['state'] = self::STATE_RUNNING;
        $this->states[$name]['next_restart_at'] = null;
        $this->states[$name]['healthy'] = false;
        $this->states[$name]['starts']++;

        return true;
    }

    /**
     * @return array<string, bool>
     */
    public function startAll(?float $now = null): array
    {
        $results = [];
        foreach (self::SERVICE_ORDER as $name) {
            if (!isset($this->config['services'][$name]) || !$this->config['services'][$name]['enabled']) {
                continue;
            }
            $results[$name] = $this->startService($name, $now);
        }

        return $results;
    }

    public function stopService(string $name): void
    {
        $this->assertConfiguredService($name);
        if (array_key_exists($name, $this->handles)) {
            $handle = $this->handles[$name];
            unset($this->handles[$name]);
            if ($this->processStopper !== null) {
                ($this->processStopper)($name, $handle);
            }
        }

        $this->states[$name]['state'] = self::STATE_STOPPED;
        $this->states[$name]['next_restart_at'] = null;
        $this->states[$name]['healthy'] = false;
    }

    public function stopAll(): void
    {
        foreach (array_reverse(self::SERVICE_ORDER) as $name) {
            if (!isset($this->states[$name])) {
                continue;
            }
            $this->stopService($name);
        }
    }

    /**
     * @return array<string, mixed>
     */
    public function recordCrash(string $name, int $exitCode = 1, ?float $now = null): array
    {
        $this->assertConfiguredService($name);
        $ts = $now ?? ($this->clock)();
        $sup = $this->config['supervisor'];

        unset($this->handles[$name]);

        $state = &$this->states[$name];
        $state['consecutive_crashes']++;
        $state['last_exit_code'] = $exitCode;
        $state['healthy'] = false;

        $cutoff = $ts - (float) $sup['window_sec'];
        $recent = [];
        foreach ($state['crash_timestamps'] as $existing) {
            if ($existing >= $cutoff) {
                $recent[] = $existing;
            }
        }
        $recent[] = $ts;
        $state['crash_timestamps'] = $recent;

        $backoffMs = $this->calculateBackoffMs($state['consecutive_crashes']);
        $state['backoff_ms'] = $backoffMs;

        if (count($recent) >= $sup['max_crashes']) {
            $state['state'] = self::STATE_CIRCUIT_OPEN;
            $state['next_restart_at'] = null;
        } else {
            $state['state'] = self::STATE_BACKOFF;
            $state['next_restart_at'] = $ts + ($backoffMs / 1000.0);
        }

        return $this->getServiceState($name);
    }

    public function recordHealthy(string $name): void
    {
        $this->assertConfiguredService($name);
        $state = &$this->states[$name];
        $state['consecutive_crashes'] = 0;
        $state['backoff_ms'] = 0;
        $state['next_restart_at'] = null;
        $state['healthy'] = true;
        if ($state['state'] !== self::STATE_CIRCUIT_OPEN) {
            $state['state'] = self::STATE_RUNNING;
        }
    }

    public function probeHealth(string $name): bool
    {
        $this->assertConfiguredService($name);
        if ($this->healthProbe === null) {
            throw new LogicException('No health probe adapter configured for SidecarSupervisor.');
        }

        $ok = ($this->healthProbe)($name, $this->config['services'][$name]);
        if ($ok) {
            $this->recordHealthy($name);
        } else {
            $this->states[$name]['healthy'] = false;
        }

        return $ok;
    }

    public function resetCircuitBreaker(string $name): void
    {
        $this->assertConfiguredService($name);
        $state = &$this->states[$name];
        $state['state'] = self::STATE_STOPPED;
        $state['consecutive_crashes'] = 0;
        $state['crash_timestamps'] = [];
        $state['backoff_ms'] = 0;
        $state['next_restart_at'] = null;
        $state['healthy'] = false;
    }

    public function shouldRestart(string $name, ?float $now = null): bool
    {
        $this->assertConfiguredService($name);
        $state = $this->states[$name];
        if ($state['state'] !== self::STATE_BACKOFF || $state['next_restart_at'] === null) {
            return false;
        }
        $ts = $now ?? ($this->clock)();

        return $ts >= $state['next_restart_at'];
    }

    /**
     * Polls running processes, updates crash/backoff/circuit state, and restarts due services.
     *
     * @return array<string, string> Map of service name => action taken
     */
    public function tick(?float $now = null): array
    {
        $ts = $now ?? ($this->clock)();
        $actions = [];

        foreach (self::SERVICE_ORDER as $name) {
            if (!isset($this->config['services'][$name]) || !$this->config['services'][$name]['enabled']) {
                continue;
            }

            $state = $this->states[$name];

            if ($state['state'] === self::STATE_RUNNING && $this->processPoller !== null && array_key_exists($name, $this->handles)) {
                $status = ($this->processPoller)($name, $this->handles[$name]);
                if (!$status['running']) {
                    $exitCode = $status['exit_code'] ?? -1;
                    $updated = $this->recordCrash($name, $exitCode, $ts);
                    $actions[$name] = $updated['state'] === self::STATE_CIRCUIT_OPEN
                        ? 'circuit_opened'
                        : 'crashed_backoff';
                    continue;
                }
            }

            if ($this->shouldRestart($name, $ts)) {
                $this->startService($name, $ts);
                $actions[$name] = 'restarted';
                continue;
            }

            if ($state['state'] === self::STATE_RUNNING && $this->healthProbe !== null) {
                $healthy = $this->probeHealth($name);
                $actions[$name] = $healthy ? 'healthy' : 'unhealthy';
            }
        }

        return $actions;
    }

    public function calculateBackoffMs(int $consecutiveCrashes): int
    {
        if ($consecutiveCrashes <= 0) {
            return 0;
        }

        $base = (int) $this->config['supervisor']['base_backoff_ms'];
        $max = (int) $this->config['supervisor']['max_backoff_ms'];

        $delay = $base;
        for ($i = 1; $i < $consecutiveCrashes; $i++) {
            if ($delay >= $max) {
                return $max;
            }
            if ($delay > intdiv($max, 2)) {
                return $max;
            }
            $delay *= 2;
        }

        return min($max, $delay);
    }

    public function hasActiveProcesses(): bool
    {
        return $this->handles !== [];
    }

    public function hasRestartableServices(): bool
    {
        foreach ($this->states as $state) {
            if ($state['state'] === self::STATE_RUNNING || $state['state'] === self::STATE_BACKOFF) {
                return true;
            }
        }

        return false;
    }

    /**
     * @param array<string, mixed> $entry
     * @return array<string, mixed>
     */
    private static function validateProcDb(array $entry, bool $enabled): array
    {
        $host = self::requireLoopbackHost($entry, 'proc-db');
        $port = self::requirePort($entry, 'proc-db');
        $db = self::requirePath($entry, 'proc-db', 'db', true);
        $tokenFile = self::requirePath($entry, 'proc-db', 'token_file', false);
        $maxBytes = self::optionalMaxBytes($entry, 'proc-db');

        $out = [
            'enabled' => $enabled,
            'host' => $host,
            'port' => $port,
            'db' => $db,
            'token_file' => $tokenFile,
        ];
        if ($maxBytes !== null) {
            $out['max_bytes'] = $maxBytes;
        }

        return $out;
    }

    /**
     * @param array<string, mixed> $entry
     * @return array<string, mixed>
     */
    private static function validateProcHttp(array $entry, bool $enabled): array
    {
        $host = self::requireLoopbackHost($entry, 'proc-http');
        $port = self::requirePort($entry, 'proc-http');
        $tokenFile = self::requirePath($entry, 'proc-http', 'token_file', false);

        $mode = $entry['mode'] ?? 'sink';
        if (!is_string($mode) || !in_array($mode, self::VALID_HTTP_MODES, true)) {
            throw new SidecarConfigException(
                "Service 'proc-http' has invalid mode; expected 'sink' or 'live'."
            );
        }

        $out = [
            'enabled' => $enabled,
            'host' => $host,
            'port' => $port,
            'mode' => $mode,
            'token_file' => $tokenFile,
        ];

        if (array_key_exists('outbox', $entry) && $entry['outbox'] !== null && $entry['outbox'] !== '') {
            $out['outbox'] = self::requirePath($entry, 'proc-http', 'outbox', false);
        }

        $maxBytes = self::optionalMaxBytes($entry, 'proc-http');
        if ($maxBytes !== null) {
            $out['max_bytes'] = $maxBytes;
        }

        return $out;
    }

    /**
     * @param array<string, mixed> $entry
     * @return array<string, mixed>
     */
    private static function validateProcRustg(array $entry, bool $enabled): array
    {
        $transport = $entry['transport'] ?? 'stdio';
        if (!is_string($transport) || !in_array($transport, self::VALID_RUSTG_TRANSPORTS, true)) {
            throw new SidecarConfigException(
                "Service 'proc-rustg' has invalid transport; expected 'tcp' or 'stdio'."
            );
        }

        $out = [
            'enabled' => $enabled,
            'transport' => $transport,
        ];

        if ($transport === 'tcp') {
            $out['host'] = self::requireLoopbackHost($entry, 'proc-rustg');
            $out['port'] = self::requirePort($entry, 'proc-rustg');
            $out['token_file'] = self::requirePath($entry, 'proc-rustg', 'token_file', false);
        } else {
            if (array_key_exists('host', $entry) && $entry['host'] !== null) {
                $out['host'] = self::requireLoopbackHost($entry, 'proc-rustg');
            }
            if (array_key_exists('port', $entry) && $entry['port'] !== null) {
                $out['port'] = self::requirePort($entry, 'proc-rustg');
            }
            if (array_key_exists('token_file', $entry) && $entry['token_file'] !== null && $entry['token_file'] !== '') {
                $out['token_file'] = self::requirePath($entry, 'proc-rustg', 'token_file', false);
            }
        }

        return $out;
    }

    /**
     * @param array<string, mixed> $entry
     * @return array<string, mixed>
     */
    private static function validateGameServer(array $entry, bool $enabled): array
    {
        $host = self::requireLoopbackHost($entry, 'game-server');
        $port = self::requirePort($entry, 'game-server');
        $tokenFile = self::requirePath($entry, 'game-server', 'token_file', false);
        $snapshotDir = self::requirePath($entry, 'game-server', 'snapshot_dir', false);
        $tickMs = $entry['tick_ms'] ?? 50;
        if (!is_int($tickMs) || $tickMs < 10) {
            throw new SidecarConfigException("Service 'game-server' field 'tick_ms' must be an integer >= 10.");
        }

        return [
            'enabled' => $enabled,
            'host' => $host,
            'port' => $port,
            'token_file' => $tokenFile,
            'snapshot_dir' => $snapshotDir,
            'tick_ms' => $tickMs,
        ];
    }

    /**
     * @param array<string, mixed> $entry
     * @return array<string, mixed>
     */
    private static function validateMtgpocket(array $entry, bool $enabled): array
    {
        $host = self::requireLoopbackHost($entry, 'mtgpocket');
        $port = self::requirePort($entry, 'mtgpocket');
        $db = self::requirePath($entry, 'mtgpocket', 'db', true);
        $tokenFile = self::requirePath($entry, 'mtgpocket', 'token_file', false);
        $entrypoint = self::requirePath($entry, 'mtgpocket', 'entrypoint', false);

        $out = [
            'enabled' => $enabled,
            'host' => $host,
            'port' => $port,
            'db' => $db,
            'token_file' => $tokenFile,
            'entrypoint' => $entrypoint,
        ];

        if (array_key_exists('verifier_url', $entry) && $entry['verifier_url'] !== null && $entry['verifier_url'] !== '') {
            $url = $entry['verifier_url'];
            if (!is_string($url) || preg_match('#^https?://#i', trim($url)) !== 1 || str_contains($url, "\0") || preg_match('/[\r\n]/', $url) === 1) {
                throw new SidecarConfigException("Service 'mtgpocket' field 'verifier_url' must be a valid http(s) URL.");
            }
            $out['verifier_url'] = trim($url);
        }

        return $out;
    }

    /**
     * @param array<string, mixed> $entry
     */
    private static function requireLoopbackHost(array $entry, string $service): string
    {
        $host = $entry['host'] ?? Security::LOOPBACK_HOST;
        if (!is_string($host) || $host !== Security::LOOPBACK_HOST) {
            $shown = is_string($host) ? $host : gettype($host);
            throw new SidecarConfigException(
                "Service '{$service}' refuses non-loopback host '{$shown}'; must be '" . Security::LOOPBACK_HOST . "'."
            );
        }

        return $host;
    }

    /**
     * @param array<string, mixed> $entry
     */
    private static function requirePort(array $entry, string $service): int
    {
        $port = $entry['port'] ?? null;
        if (!is_int($port) || $port < self::MIN_PORT || $port > self::MAX_PORT) {
            throw new SidecarConfigException(
                sprintf("Service '%s' port must be an integer between %d and %d.", $service, self::MIN_PORT, self::MAX_PORT)
            );
        }

        return $port;
    }

    /**
     * @param array<string, mixed> $entry
     */
    private static function requirePath(array $entry, string $service, string $field, bool $checkWalSidecars): string
    {
        $path = $entry[$field] ?? null;
        if (!is_string($path) || trim($path) === '') {
            throw new SidecarConfigException("Service '{$service}' field '{$field}' must be a non-empty path.");
        }

        return Security::rejectSymlinks($path, $checkWalSidecars);
    }

    /**
     * @param array<string, mixed> $entry
     */
    private static function optionalMaxBytes(array $entry, string $service): ?int
    {
        if (!array_key_exists('max_bytes', $entry) || $entry['max_bytes'] === null) {
            return null;
        }
        $maxBytes = $entry['max_bytes'];
        if (!is_int($maxBytes) || $maxBytes < 1 || $maxBytes > Security::HARD_MAX_PAYLOAD_BYTES) {
            throw new SidecarConfigException(
                sprintf("Service '%s' field 'max_bytes' must be between 1 and %d.", $service, Security::HARD_MAX_PAYLOAD_BYTES)
            );
        }

        return $maxBytes;
    }

    /**
     * @param array<string, mixed> $array
     */
    private static function requirePositiveInt(array $array, string $key, int $default): int
    {
        if (!array_key_exists($key, $array)) {
            return $default;
        }
        $val = $array[$key];
        if (!is_int($val) || $val < 1) {
            throw new SidecarConfigException("supervisor.{$key} must be a positive integer.");
        }

        return $val;
    }

    /**
     * @param array<string, mixed> $svc
     * @return list<string>
     */
    private function buildProcDbArgs(string $php, string $script, array $svc): array
    {
        $args = [
            $php,
            $script,
            '--host',
            $svc['host'],
            '--port',
            (string) $svc['port'],
            '--db',
            $svc['db'],
            '--token-file',
            $svc['token_file'],
        ];
        if (isset($svc['max_bytes'])) {
            $args[] = '--max-bytes';
            $args[] = (string) $svc['max_bytes'];
        }

        return $args;
    }

    /**
     * @param array<string, mixed> $svc
     * @return list<string>
     */
    private function buildProcHttpArgs(string $php, string $script, array $svc): array
    {
        $args = [
            $php,
            $script,
            '--host',
            $svc['host'],
            '--port',
            (string) $svc['port'],
            '--token-file',
            $svc['token_file'],
            '--mode',
            $svc['mode'],
        ];
        if (isset($svc['outbox'])) {
            $args[] = '--outbox';
            $args[] = $svc['outbox'];
        }
        if (isset($svc['max_bytes'])) {
            $args[] = '--max-bytes';
            $args[] = (string) $svc['max_bytes'];
        }

        return $args;
    }

    /**
     * @param array<string, mixed> $svc
     * @return list<string>
     */
    private function buildProcRustgArgs(string $php, string $script, array $svc): array
    {
        $args = [
            $php,
            $script,
            '--transport',
            $svc['transport'],
        ];
        if ($svc['transport'] === 'tcp') {
            $args[] = '--host';
            $args[] = $svc['host'];
            $args[] = '--port';
            $args[] = (string) $svc['port'];
            $args[] = '--token-file';
            $args[] = $svc['token_file'];
        }

        return $args;
    }

    /**
     * @param array<string, mixed> $svc
     * @return list<string>
     */
    private function buildGameServerArgs(string $php, string $script, array $svc): array
    {
        return [
            $php,
            $script,
            '--host',
            $svc['host'],
            '--port',
            (string) $svc['port'],
            '--token-file',
            $svc['token_file'],
            '--snapshot-dir',
            $svc['snapshot_dir'],
            '--tick-ms',
            (string) $svc['tick_ms'],
        ];
    }

    /**
     * @param array<string, mixed> $svc
     * @return list<string>
     */
    private function buildMtgpocketArgs(string $php, string $script, array $svc): array
    {
        $args = [
            $php,
            $script,
            '--host',
            $svc['host'],
            '--port',
            (string) $svc['port'],
            '--db',
            $svc['db'],
            '--token-file',
            $svc['token_file'],
            '--entrypoint',
            $svc['entrypoint'],
        ];
        if (isset($svc['verifier_url'])) {
            $args[] = '--verifier-url';
            $args[] = $svc['verifier_url'];
        }

        return $args;
    }

    private function assertConfiguredService(string $name): void
    {
        if (!isset($this->states[$name])) {
            throw new SidecarConfigException("Service '{$name}' is not configured.");
        }
    }
}
