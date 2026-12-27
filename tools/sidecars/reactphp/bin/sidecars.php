<?php

declare(strict_types=1);

$loader = require __DIR__ . '/../vendor/autoload.php';
$loader->addPsr4('Civ13Core\\Sidecars\\', dirname(__DIR__) . '/src/', true);

use Civ13Core\Sidecars\SidecarConfigException;
use Civ13Core\Sidecars\SidecarSupervisor;

$options = getopt('', ['config:', 'dry-run']);
$configPath = isset($options['config']) && is_string($options['config']) ? $options['config'] : '';
$dryRun = array_key_exists('dry-run', $options);

if ($configPath === '') {
    fwrite(STDERR, "Usage: php bin/sidecars.php --config <path> [--dry-run]\n");
    exit(2);
}

if ($dryRun) {
    try {
        $supervisor = SidecarSupervisor::fromConfigFile($configPath);
        $plan = $supervisor->buildCommandPlan();
        $encoded = json_encode($plan, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
        fwrite(STDOUT, $encoded . "\n");
        exit(0);
    } catch (SidecarConfigException $e) {
        fwrite(STDERR, $e->getMessage() . "\n");
        exit(2);
    }
}

$repoRoot = dirname(__DIR__, 4);
$cwd = is_dir($repoRoot) ? $repoRoot : (getcwd() ?: __DIR__);

$starter = static function (string $name, array $command, array $svc) use ($cwd): array {
    $descriptors = [
        0 => ['pipe', 'r'],
        1 => STDOUT,
        2 => STDERR,
    ];
    $pipes = [];
    $proc = @proc_open($command, $descriptors, $pipes, $cwd);
    if (!is_resource($proc)) {
        throw new RuntimeException("Failed to spawn sidecar '{$name}'.");
    }
    if (isset($svc['transport']) && $svc['transport'] === 'stdio') {
        // Keep stdin open for stdio worker framing.
    } elseif (isset($pipes[0]) && is_resource($pipes[0])) {
        fclose($pipes[0]);
        unset($pipes[0]);
    }
    $status = proc_get_status($proc);

    return [
        'resource' => $proc,
        'pipes' => $pipes,
        'pid' => is_array($status) ? ($status['pid'] ?? null) : null,
        'last_exit_code' => null,
    ];
};

$poller = static function (string $name, mixed $handle): array {
    if (!is_array($handle) || !isset($handle['resource']) || !is_resource($handle['resource'])) {
        return ['running' => false, 'exit_code' => -1];
    }
    $status = proc_get_status($handle['resource']);
    if (!is_array($status)) {
        return ['running' => false, 'exit_code' => -1];
    }
    if ($status['running']) {
        return ['running' => true, 'exit_code' => null];
    }
    $exitCode = is_int($status['exitcode']) ? $status['exitcode'] : -1;
    foreach ($handle['pipes'] as $pipe) {
        if (is_resource($pipe)) {
            fclose($pipe);
        }
    }
    proc_close($handle['resource']);

    return ['running' => false, 'exit_code' => $exitCode];
};

$stopper = static function (string $name, mixed $handle): void {
    if (!is_array($handle) || !isset($handle['resource']) || !is_resource($handle['resource'])) {
        return;
    }
    foreach ($handle['pipes'] as $pipe) {
        if (is_resource($pipe)) {
            fclose($pipe);
        }
    }
    $proc = $handle['resource'];
    $status = proc_get_status($proc);
    if (is_array($status) && $status['running']) {
        @proc_terminate($proc);
        $deadline = microtime(true) + 3.0;
        while (microtime(true) < $deadline) {
            $status = proc_get_status($proc);
            if (!is_array($status) || !$status['running']) {
                break;
            }
            usleep(50_000);
        }
        $status = proc_get_status($proc);
        if (is_array($status) && $status['running']) {
            @proc_terminate($proc, 9);
        }
    }
    @proc_close($proc);
};

$healthProbe = static function (string $name, array $svc): bool {
    if (!isset($svc['host'], $svc['port'])) {
        return true;
    }
    $host = (string) $svc['host'];
    $port = (int) $svc['port'];
    if ($name === 'proc-db' || $name === 'proc-http' || $name === 'mtgpocket') {
        $context = stream_context_create([
            'http' => [
                'method' => 'GET',
                'timeout' => 0.5,
                'ignore_errors' => true,
            ],
        ]);
        $healthPath = $name === 'mtgpocket' ? '/internal/v1/health' : '/health';
        $body = @file_get_contents("http://{$host}:{$port}{$healthPath}", false, $context);
        if ($body === false) {
            return false;
        }
        $decoded = json_decode($body, true);

        return is_array($decoded) && ($decoded['ok'] ?? false) === true;
    }

    $errno = 0;
    $errstr = '';
    $conn = @stream_socket_client("tcp://{$host}:{$port}", $errno, $errstr, 0.5);
    if (!is_resource($conn)) {
        return false;
    }
    fclose($conn);

    return true;
};

try {
    $supervisor = SidecarSupervisor::fromConfigFile(
        $configPath,
        null,
        $starter,
        $stopper,
        $poller,
        $healthProbe
    );
} catch (SidecarConfigException $e) {
    fwrite(STDERR, $e->getMessage() . "\n");
    exit(2);
}

$stopping = false;
$requestStop = static function () use (&$stopping): void {
    $stopping = true;
};

if (function_exists('pcntl_async_signals') && function_exists('pcntl_signal')) {
    pcntl_async_signals(true);
    pcntl_signal(SIGINT, $requestStop);
    pcntl_signal(SIGTERM, $requestStop);
}
if (function_exists('sapi_windows_set_ctrl_handler')) {
    sapi_windows_set_ctrl_handler(static function (int $event) use (&$stopping): bool {
        if ($event === PHP_WINDOWS_EVENT_CTRL_C || $event === PHP_WINDOWS_EVENT_CTRL_BREAK) {
            $stopping = true;
            return true;
        }
        return false;
    });
}

register_shutdown_function(static function () use ($supervisor): void {
    $supervisor->stopAll();
});

$supervisor->startAll();

while (!$stopping && $supervisor->hasRestartableServices()) {
    $actions = $supervisor->tick();
    foreach ($actions as $svcName => $action) {
        if ($action === 'circuit_opened' || $action === 'crashed_backoff' || $action === 'restarted') {
            $state = $supervisor->getServiceState($svcName);
            fwrite(
                STDERR,
                sprintf(
                    "[sidecars] %s %s (crashes=%d backoff_ms=%d exit=%s)\n",
                    $svcName,
                    $action,
                    $state['consecutive_crashes'],
                    $state['backoff_ms'],
                    $state['last_exit_code'] === null ? 'n/a' : (string) $state['last_exit_code']
                )
            );
        }
    }
    usleep(100_000);
}

$supervisor->stopAll();
exit(0);
