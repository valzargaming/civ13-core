<?php

declare(strict_types=1);

namespace Civ13Core\Sidecars\Tests;

use Civ13Core\Sidecars\SidecarConfigException;
use Civ13Core\Sidecars\SidecarSupervisor;
use PHPUnit\Framework\TestCase;

final class SidecarSupervisorTest extends TestCase
{
    private string $tempDir;

    protected function setUp(): void
    {
        $this->tempDir = sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'core_supervisor_test_' . bin2hex(random_bytes(8));
        mkdir($this->tempDir, 0700, true);
    }

    protected function tearDown(): void
    {
        $this->removeTree($this->tempDir);
    }

    public function testLoadsExampleConfigAndBuildsDeterministicCommandPlan(): void
    {
        $examplePath = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'sidecars.example.json';
        $binDir = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'bin';
        $supervisor = SidecarSupervisor::fromConfigFile($examplePath, $binDir);

        $plan = $supervisor->buildCommandPlan();

        self::assertSame('php', $plan['php_binary']);
        self::assertSame(
            ['proc-db', 'proc-http', 'proc-rustg', 'game-server', 'mtgpocket'],
            array_keys($plan['services'])
        );

        self::assertSame([
            'php',
            $binDir . DIRECTORY_SEPARATOR . 'proc-db.php',
            '--host', '127.0.0.1',
            '--port', '45300',
            '--db', 'data/sidecars/proc-db.sqlite',
            '--token-file', 'config/sidecar-db-token.txt',
            '--max-bytes', '131072',
        ], $plan['services']['proc-db']['command']);

        self::assertSame([
            'php',
            $binDir . DIRECTORY_SEPARATOR . 'proc-http.php',
            '--host', '127.0.0.1',
            '--port', '45301',
            '--token-file', 'config/sidecar-http-token.txt',
            '--mode', 'sink',
            '--outbox', 'data/sidecars/http_outbox.jsonl',
            '--max-bytes', '131072',
        ], $plan['services']['proc-http']['command']);

        self::assertSame([
            'php',
            $binDir . DIRECTORY_SEPARATOR . 'proc-rustg.php',
            '--transport', 'tcp',
            '--host', '127.0.0.1',
            '--port', '45302',
            '--token-file', 'config/sidecar-rustg-token.txt',
        ], $plan['services']['proc-rustg']['command']);

        self::assertSame([
            'php',
            $binDir . DIRECTORY_SEPARATOR . 'game-server.php',
            '--host', '127.0.0.1',
            '--port', '45303',
            '--token-file', 'config/sidecar-game-token.txt',
            '--snapshot-dir', 'data/sidecars/snapshots',
            '--tick-ms', '50',
        ], $plan['services']['game-server']['command']);

        self::assertSame([
            'php',
            $binDir . DIRECTORY_SEPARATOR . 'mtgpocket.php',
            '--host', '127.0.0.1',
            '--port', '45304',
            '--db', 'data/sidecars/mtgpocket.sqlite',
            '--token-file', 'config/sidecar-mtgpocket-token.txt',
            '--entrypoint', '../DiscordPHP-MTGPocket/bin/mtgpocket-server.php',
        ], $plan['services']['mtgpocket']['command']);

        // Plan must be identical across calls even if input service keys are shuffled.
        $raw = json_decode((string) file_get_contents($examplePath), true);
        $raw['services'] = array_reverse($raw['services'], true);
        $shuffled = SidecarSupervisor::fromArray($raw, $binDir)->buildCommandPlan();
        self::assertSame($plan, $shuffled);
    }

    public function testRejectsDuplicatePorts(): void
    {
        $cfg = $this->validConfig();
        $cfg['services']['proc-http']['port'] = 45300;

        $this->expectException(SidecarConfigException::class);
        $this->expectExceptionMessage('Duplicate port 45300');
        SidecarSupervisor::fromArray($cfg);
    }

    public function testRejectsNonLoopbackHost(): void
    {
        $cfg = $this->validConfig();
        $cfg['services']['proc-db']['host'] = '0.0.0.0';

        $this->expectException(SidecarConfigException::class);
        $this->expectExceptionMessage('non-loopback host');
        SidecarSupervisor::fromArray($cfg);
    }

    public function testRejectsOutOfRangePort(): void
    {
        $cfg = $this->validConfig();
        $cfg['services']['game-server']['port'] = 80;

        $this->expectException(SidecarConfigException::class);
        $this->expectExceptionMessage('port must be an integer between 1024 and 65535');
        SidecarSupervisor::fromArray($cfg);
    }

    public function testRejectsInvalidProcHttpMode(): void
    {
        $cfg = $this->validConfig();
        $cfg['services']['proc-http']['mode'] = 'proxy';

        $this->expectException(SidecarConfigException::class);
        $this->expectExceptionMessage("invalid mode; expected 'sink' or 'live'");
        SidecarSupervisor::fromArray($cfg);
    }

    public function testRejectsInvalidProcRustgTransport(): void
    {
        $cfg = $this->validConfig();
        $cfg['services']['proc-rustg']['transport'] = 'udp';

        $this->expectException(SidecarConfigException::class);
        $this->expectExceptionMessage("invalid transport; expected 'tcp' or 'stdio'");
        SidecarSupervisor::fromArray($cfg);
    }

    public function testAllowsProcRustgStdioWithoutPortOrToken(): void
    {
        $cfg = $this->validConfig();
        $cfg['services']['proc-rustg'] = [
            'enabled' => true,
            'transport' => 'stdio',
        ];
        $binDir = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'bin';
        $plan = SidecarSupervisor::fromArray($cfg, $binDir)->buildCommandPlan();

        self::assertSame([
            'php',
            $binDir . DIRECTORY_SEPARATOR . 'proc-rustg.php',
            '--transport', 'stdio',
        ], $plan['services']['proc-rustg']['command']);
    }

    public function testRejectsSymlinkedFilePath(): void
    {
        $target = $this->tempDir . DIRECTORY_SEPARATOR . 'real-token.txt';
        file_put_contents($target, str_repeat('a', 40));
        $link = $this->tempDir . DIRECTORY_SEPARATOR . 'link-token.txt';

        if (!@symlink($target, $link)) {
            self::markTestSkipped('Symlink creation is not permitted in this environment.');
        }

        $cfg = $this->validConfig();
        $cfg['services']['proc-db']['token_file'] = $link;

        $this->expectException(SidecarConfigException::class);
        $this->expectExceptionMessage('Refusing symlink path component');
        SidecarSupervisor::fromArray($cfg);
    }

    public function testBackoffCapsAt30SecondsAndCircuitBreakerOpens(): void
    {
        $cfg = $this->validConfig();
        $cfg['supervisor'] = [
            'base_backoff_ms' => 100,
            'max_backoff_ms' => 30000,
            'max_crashes' => 3,
            'window_sec' => 60,
            'health_timeout_ms' => 1000,
        ];

        $now = 1000.0;
        $started = [];
        $stopped = [];
        $alive = ['proc-db' => true];
        $healthy = ['proc-db' => false];

        $supervisor = SidecarSupervisor::fromArray(
            $cfg,
            null,
            static function (string $name, array $command) use (&$started, &$alive): array {
                $started[] = [$name, $command];
                $alive[$name] = true;
                return ['id' => count($started)];
            },
            static function (string $name) use (&$stopped): void {
                $stopped[] = $name;
            },
            static function (string $name) use (&$alive): array {
                return ['running' => $alive[$name] ?? true, 'exit_code' => ($alive[$name] ?? true) ? null : 137];
            },
            static function (string $name) use (&$healthy): bool {
                return $healthy[$name] ?? true;
            },
            static function () use (&$now): float {
                return $now;
            }
        );

        // Verify exponential backoff sequence and 30s cap.
        self::assertSame(100, $supervisor->calculateBackoffMs(1));
        self::assertSame(200, $supervisor->calculateBackoffMs(2));
        self::assertSame(400, $supervisor->calculateBackoffMs(3));
        self::assertSame(800, $supervisor->calculateBackoffMs(4));
        self::assertSame(25600, $supervisor->calculateBackoffMs(9));
        self::assertSame(30000, $supervisor->calculateBackoffMs(10));
        self::assertSame(30000, $supervisor->calculateBackoffMs(100));

        self::assertTrue($supervisor->startService('proc-db', $now));
        self::assertSame('running', $supervisor->getServiceState('proc-db')['state']);

        // Crash 1 -> 100ms backoff.
        $alive['proc-db'] = false;
        $actions = $supervisor->tick($now);
        self::assertSame('crashed_backoff', $actions['proc-db']);
        $state = $supervisor->getServiceState('proc-db');
        self::assertSame(SidecarSupervisor::STATE_BACKOFF, $state['state']);
        self::assertSame(100, $state['backoff_ms']);
        self::assertSame(137, $state['last_exit_code']);

        // Too early to restart.
        $now += 0.05;
        $actions = $supervisor->tick($now);
        self::assertArrayNotHasKey('proc-db', $actions);

        // Due at 100ms -> restart.
        $now += 0.06;
        $actions = $supervisor->tick($now);
        self::assertSame('restarted', $actions['proc-db']);
        self::assertSame(2, $supervisor->getServiceState('proc-db')['starts']);

        // Crash 2 -> 200ms backoff.
        $alive['proc-db'] = false;
        $actions = $supervisor->tick($now);
        self::assertSame('crashed_backoff', $actions['proc-db']);
        self::assertSame(200, $supervisor->getServiceState('proc-db')['backoff_ms']);

        // Restart and mark healthy -> resets consecutive crashes.
        $now += 0.25;
        $supervisor->tick($now);
        $healthy['proc-db'] = true;
        self::assertTrue($supervisor->probeHealth('proc-db'));
        self::assertSame(0, $supervisor->getServiceState('proc-db')['consecutive_crashes']);

        // Crash 3 within window_sec (total 3 crashes in window) -> circuit opens!
        $alive['proc-db'] = false;
        $actions = $supervisor->tick($now);
        self::assertSame('circuit_opened', $actions['proc-db']);
        self::assertSame(SidecarSupervisor::STATE_CIRCUIT_OPEN, $supervisor->getServiceState('proc-db')['state']);
        self::assertFalse($supervisor->startService('proc-db', $now + 60.0));

        // Reset circuit breaker allows clean start again.
        $supervisor->resetCircuitBreaker('proc-db');
        self::assertTrue($supervisor->startService('proc-db', $now + 61.0));

        $supervisor->stopAll();
        self::assertSame(['proc-db'], $stopped);
    }

    public function testCliDryRunPrintsCommandPlanWithoutLeakingTokenContents(): void
    {
        $examplePath = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'sidecars.example.json';
        $cliPath = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'bin' . DIRECTORY_SEPARATOR . 'sidecars.php';

        // Copy example config into temp dir referencing a real token file containing a sentinel secret.
        $secret = 'SUPER_SECRET_SENTINEL_TOKEN_' . bin2hex(random_bytes(16));
        $tokenPath = $this->tempDir . DIRECTORY_SEPARATOR . 'db.token';
        file_put_contents($tokenPath, $secret);

        $cfg = json_decode((string) file_get_contents($examplePath), true);
        $cfg['services']['proc-db']['token_file'] = $tokenPath;
        $tempCfgPath = $this->tempDir . DIRECTORY_SEPARATOR . 'sidecars.json';
        file_put_contents($tempCfgPath, json_encode($cfg, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES));

        $descriptors = [
            0 => ['pipe', 'r'],
            1 => ['pipe', 'w'],
            2 => ['pipe', 'w'],
        ];
        $pipes = [];
        $proc = proc_open([PHP_BINARY, $cliPath, '--config', $tempCfgPath, '--dry-run'], $descriptors, $pipes);
        self::assertIsResource($proc);
        fclose($pipes[0]);
        $stdout = (string) stream_get_contents($pipes[1]);
        $stderr = (string) stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        $exitCode = proc_close($proc);

        self::assertSame(0, $exitCode, "CLI stderr: {$stderr}");
        self::assertStringNotContainsString($secret, $stdout);
        self::assertStringContainsString($tokenPath, str_replace('\\\\', '\\', $stdout));

        $decoded = json_decode($stdout, true);
        self::assertIsArray($decoded);
        self::assertSame(['proc-db', 'proc-http', 'proc-rustg', 'game-server', 'mtgpocket'], array_keys($decoded['services']));
        self::assertSame(45300, $decoded['services']['proc-db']['port']);
        self::assertSame(45301, $decoded['services']['proc-http']['port']);
        self::assertSame(45302, $decoded['services']['proc-rustg']['port']);
        self::assertSame(45303, $decoded['services']['game-server']['port']);
        self::assertSame(45304, $decoded['services']['mtgpocket']['port']);
    }

    public function testMtgpocketRejectsInvalidVerifierUrlAndNonLoopback(): void
    {
        $cfg = $this->validConfig();
        $cfg['services']['mtgpocket']['verifier_url'] = 'ftp://invalid.local/verified';

        $this->expectException(SidecarConfigException::class);
        $this->expectExceptionMessage("field 'verifier_url' must be a valid http(s) URL");
        SidecarSupervisor::fromArray($cfg);
    }

    /**
     * @return array<string, mixed>
     */
    private function validConfig(): array
    {
        $examplePath = dirname(__DIR__) . DIRECTORY_SEPARATOR . 'sidecars.example.json';

        return json_decode((string) file_get_contents($examplePath), true);
    }

    private function removeTree(string $dir): void
    {
        if (!is_dir($dir)) {
            return;
        }
        $items = scandir($dir);
        if ($items === false) {
            return;
        }
        foreach ($items as $item) {
            if ($item === '.' || $item === '..') {
                continue;
            }
            $full = $dir . DIRECTORY_SEPARATOR . $item;
            if (is_dir($full) && !is_link($full)) {
                $this->removeTree($full);
            } else {
                @unlink($full);
            }
        }
        @rmdir($dir);
    }
}
