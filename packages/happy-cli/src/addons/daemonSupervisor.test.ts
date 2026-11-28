import { afterEach, beforeEach, describe, expect, it, vi, type MockInstance } from 'vitest';

const mocks = vi.hoisted(() => ({
    readDaemonState: vi.fn(),
    isCurrent: vi.fn(),
    execFileSync: vi.fn(),
}));

vi.mock('@/persistence', () => ({ readDaemonState: mocks.readDaemonState }));
vi.mock('@/daemon/controlClient', () => ({ isDaemonRunningCurrentlyInstalledHappyVersion: mocks.isCurrent }));
vi.mock('node:child_process', async (importOriginal) => ({
    ...(await importOriginal<typeof import('node:child_process')>()),
    execFileSync: mocks.execFileSync,
}));
vi.mock('@/ui/logger', () => ({ logger: { debug: vi.fn(), warn: vi.fn() } }));

import { exitForSupervisor, restartRunningDaemonThroughItsSupervisor } from './daemonSupervisor';

let exit: MockInstance<typeof process.exit>;
beforeEach(() => {
    vi.stubEnv('HAPPY_DAEMON_SUPERVISOR', '');
    vi.stubEnv('XPC_SERVICE_NAME', '');
    mocks.readDaemonState.mockReset();
    mocks.isCurrent.mockReset();
    mocks.execFileSync.mockReset();
    exit = vi.spyOn(process, 'exit').mockImplementation((() => undefined) as never);
});
afterEach(() => {
    exit.mockRestore();
    vi.unstubAllEnvs();
});

describe('daemon supervisor addons', () => {
    it('restarts a supervised daemon of another version through systemd and exits', async () => {
        mocks.readDaemonState.mockResolvedValue({ supervisor: 'systemd:happy-cli-daemon.service' });
        mocks.isCurrent.mockResolvedValue(true);
        vi.spyOn(console, 'log').mockImplementation(() => {});
        await restartRunningDaemonThroughItsSupervisor(null);
        expect(mocks.execFileSync).toHaveBeenCalledWith('systemctl', ['--user', 'restart', 'happy-cli-daemon.service'], expect.any(Object));
        expect(exit).toHaveBeenCalledWith(0);
    });

    it('leaves an unsupervised daemon, or this process\'s own service, to the caller', async () => {
        mocks.readDaemonState.mockResolvedValue({});
        await restartRunningDaemonThroughItsSupervisor(null);
        mocks.readDaemonState.mockResolvedValue({ supervisor: 'launchd:com.happy.cli-daemon' });
        await restartRunningDaemonThroughItsSupervisor('launchd:com.happy.cli-daemon');
        expect(mocks.execFileSync).not.toHaveBeenCalled();
        expect(exit).not.toHaveBeenCalled();
    });

    it('exits 75 for a supervised handoff and returns for an unsupervised one', () => {
        exitForSupervisor(null);
        expect(exit).not.toHaveBeenCalled();
        exitForSupervisor('launchd:com.happy.cli-daemon');
        expect(exit).toHaveBeenCalledWith(75);
    });
});
