import { describe, it, expect, afterEach } from 'bun:test';
import { spawn } from 'child_process';
import { once } from 'events';
import { createInterface } from 'readline';
import { killProcessTree, collectDescendantIdentities } from '../../src/shared/kill-process-tree.js';
import { captureProcessStartToken } from '../../src/shared/process-identity.js';
import { isPidAlive } from '../../src/supervisor/process-registry.js';

/**
 * The parts of tree-kill that are genuinely runnable on BOTH platforms.
 *
 * Most of the reuse suite is `describe.if(isPosix)` — its fixtures depend on
 * `/bin/sh`, `pgrep` and SIGTERM semantics that have no Windows equivalent —
 * so it runs on ubuntu only. That left three Windows-specific mechanisms with
 * no executing coverage anywhere, and they are exactly the ones that cannot be
 * verified locally:
 *
 *   1. the CIM process-table read (descendant discovery),
 *   2. taskkill exit-code classification (not-found tolerated, real failures
 *      surfaced),
 *   3. the root identity gate short-circuiting before `taskkill /T /F`.
 *
 * A format or behaviour difference in any of those would silently skip every
 * descendant as "reused" and bring back #2313 while the code still looked
 * guarded. Everything here therefore uses a platform-appropriate fixture and
 * asserts through the PRODUCTION helpers, so the Windows job exercises the
 * Windows implementations rather than skipping.
 */

let cleanup: (() => Promise<void>) | undefined;

function settle(ms: number): Promise<void> {
  return new Promise(resolve => setTimeout(resolve, ms));
}

async function waitUntil(predicate: () => boolean, timeoutMs: number): Promise<boolean> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return true;
    await settle(50);
  }
  return predicate();
}

// 由真正的子进程报告 PID。Windows 进程表中还可能有控制台进程，
// 枚举顺序不能证明第一个条目就是本轮启动的子进程。
async function spawnTwoLevelTree() {
  const root = spawn('node', ['-e', `
    require('child_process').spawn(process.execPath, ['-e',
      'console.log(process.pid); setTimeout(() => {}, 120000)'
    ], { stdio: 'inherit', windowsHide: true });
    setTimeout(() => {}, 120000);
  `], { stdio: ['ignore', 'pipe', 'inherit'], windowsHide: true });
  const rootPid = root.pid;
  if (!rootPid) throw new Error('测试父进程启动失败');
  cleanup = async () => {
    if (root.exitCode === null && root.signalCode === null) await killProcessTree(rootPid);
  };
  const output = createInterface({ input: root.stdout! });
  const [line] = await once(output, 'line', { signal: AbortSignal.timeout(10_000) });
  output.close();
  const childPid = Number(line);
  expect(Number.isSafeInteger(childPid) && childPid > 0).toBe(true);
  const descendants = await collectDescendantIdentities(rootPid);
  expect(descendants.map(child => child.pid)).toContain(childPid);
  return { rootPid, childPid };
}

afterEach(async () => {
  const teardown = cleanup;
  cleanup = undefined;
  await teardown?.();
});

describe('killProcessTree end-to-end on this platform', () => {
  it('discovers descendants through the production enumeration', async () => {
    const { childPid } = await spawnTwoLevelTree();
    expect(isPidAlive(childPid)).toBe(true);
  }, 60_000);

  it('kills the root AND its descendant', async () => {
    const { rootPid, childPid } = await spawnTwoLevelTree();

    await killProcessTree(rootPid);

    expect(await waitUntil(() => !isPidAlive(rootPid), 20_000)).toBe(true);
    expect(await waitUntil(() => !isPidAlive(childPid), 20_000)).toBe(true);
  }, 60_000);

  it('treats an already-dead target as success, not failure', async () => {
    // Windows: taskkill exits 128 / "not found". POSIX: ESRCH. Both are the
    // tolerated case — a throw here would make `server stop` report a failed
    // stop for a server that had already exited.
    const { rootPid: pid } = await spawnTwoLevelTree();

    await killProcessTree(pid);
    expect(await waitUntil(() => !isPidAlive(pid), 20_000)).toBe(true);

    // Second call against the corpse must resolve, not reject.
    await killProcessTree(pid);
  }, 60_000);

  it('is a complete no-op when the root identity does not match', async () => {
    const { rootPid, childPid } = await spawnTwoLevelTree();

    // A token that cannot belong to this process: the gate must short-circuit
    // BEFORE taskkill /T /F, leaving the subtree untouched.
    await killProcessTree(rootPid, { expectedStartToken: 'not-this-processes-start-token' });

    await settle(1_000);
    expect(isPidAlive(rootPid)).toBe(true);
    expect(isPidAlive(childPid)).toBe(true);
  }, 60_000);

  it('still kills when the supplied root identity matches', async () => {
    // The other half: without this, the no-op case above would pass for a
    // build where the gate rejected everything.
    const { rootPid, childPid } = await spawnTwoLevelTree();

    const token = captureProcessStartToken(rootPid);
    expect(token).not.toBeNull();

    await killProcessTree(rootPid, { expectedStartToken: token });

    expect(await waitUntil(() => !isPidAlive(rootPid), 20_000)).toBe(true);
    expect(await waitUntil(() => !isPidAlive(childPid), 20_000)).toBe(true);
  }, 60_000);
});
