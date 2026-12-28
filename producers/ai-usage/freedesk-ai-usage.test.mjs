import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { copyFile, mkdtemp, readFile, readdir, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';
import { claudeWindows, codexWindows } from './freedesk-ai-usage.mjs';

const producer = fileURLToPath(new URL('./freedesk-ai-usage.mjs', import.meta.url));
const wrapper = fileURLToPath(new URL('./claude-status-line.sh', import.meta.url));
const installer = fileURLToPath(new URL('./install-codex.sh', import.meta.url));
const restrictedPath = '/usr/bin:/bin:/usr/sbin:/sbin';

test('Claude uses the aggregate weekly window and validates percentages', () => {
    assert.deepEqual(claudeWindows({}), []);
    assert.deepEqual(claudeWindows({ rate_limits: { seven_day: { used_percentage: '50' } } }), []);
    assert.deepEqual(claudeWindows({ rate_limits: { seven_day: { used_percentage: 101 } } }), []);
    assert.deepEqual(claudeWindows({ rate_limits: {
        five_hour: { used_percentage: 8 },
        seven_day: { used_percentage: 99.9, resets_at: 2000 },
    } }), [{ durationMinutes: 10080, usedPercent: 99.9, resetsAt: 2000 }]);
});

test('Codex prefers its named bucket, accepts the legacy response and preserves window durations', () => {
    const weekly = { windowDurationMins: 10080, usedPercent: 0, resetsAt: 2000 };
    const short = { windowDurationMins: 300, usedPercent: 50, resetsAt: null };
    const expected = [
        { durationMinutes: 10080, usedPercent: 0, resetsAt: 2000 },
        { durationMinutes: 300, usedPercent: 50, resetsAt: null },
    ];
    assert.deepEqual(codexWindows({
        rateLimits: { primary: short, secondary: null },
        rateLimitsByLimitId: { codex: { primary: weekly, secondary: short } },
    }), expected);
    assert.deepEqual(codexWindows({ rateLimits: { primary: weekly, secondary: short } }), expected);
    assert.deepEqual(codexWindows({ rateLimits: { limitId: 'other', primary: weekly } }), []);
    assert.deepEqual(codexWindows({ rateLimits: { primary: { ...weekly, windowDurationMins: null } } }), []);
});

test('producer CLI writes redacted snapshots using Claude stdin and the Codex stdio handshake', async (t) => {
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-ai-&-usage-'));
    t.after(() => rm(directory, { recursive: true, force: true }));
    const snapshots = join(directory, 'ai-usage');
    const mock = join(directory, 'mock-codex');
    await writeFile(mock, `#!/usr/bin/env node
const assert = require('node:assert/strict');
const readline = require('node:readline');
assert.deepEqual(process.argv.slice(2), ['app-server', '--listen', 'stdio://']);
const methods = [];
readline.createInterface({ input: process.stdin }).on('line', line => {
    const message = JSON.parse(line);
    methods.push(message.method);
    if (message.method === 'initialize') {
        assert.equal(message.params.clientInfo.name, 'freedesk_ai_usage');
        console.log(JSON.stringify({ id: message.id, result: {} }));
    }
    if (message.method === 'account/rateLimits/read') {
        assert.deepEqual(methods, ['initialize', 'initialized', 'account/rateLimits/read']);
        console.log(JSON.stringify({ id: message.id, result: {
            accountId: 'omitted-from-snapshot',
            rateLimits: { primary: null, secondary: { windowDurationMins: 10080, usedPercent: 20 } }
        } }));
    }
});
`, { mode: 0o700 });

    const job = spawnSync(installer, ['--print-plist', process.execPath, mock], {
        env: { ...process.env, PATH: restrictedPath, FREEDESK_SUPPORT_DIR: directory }, encoding: 'utf8',
    });
    assert.equal(job.status, 0, job.stderr);
    const parsed = spawnSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', '--', '-'],
        { input: job.stdout, encoding: 'utf8' });
    assert.equal(parsed.status, 0, parsed.stderr);
    const plist = JSON.parse(parsed.stdout);
    assert.equal(plist.StartInterval, 300);
    assert.equal(plist.RunAtLoad, true);
    assert.deepEqual(plist.ProgramArguments.slice(2), ['codex', mock]);
    assert.equal(plist.EnvironmentVariables.FREEDESK_SUPPORT_DIR, directory);

    const run = (args, input) => spawnSync(process.execPath, [producer, ...args], {
        env: { ...process.env, ...plist.EnvironmentVariables },
        encoding: 'utf8',
        input,
        timeout: 15_000,
    });
    const claude = run(['claude'], JSON.stringify({
        session_id: 'omitted-from-snapshot',
        rate_limits: { seven_day: { used_percentage: 75, resets_at: 2000 } },
    }));
    assert.equal(claude.status, 0, claude.stderr);
    const codex = run(['codex', mock]);
    assert.equal(codex.status, 0, codex.stderr);
    assert.deepEqual((await readdir(snapshots)).sort(), ['.claude.lock', '.codex.lock', 'claude.json', 'codex.json']);

    const claudePath = join(snapshots, 'claude.json');
    const claudeRaw = await readFile(claudePath, 'utf8');
    const claudeSnapshot = JSON.parse(claudeRaw);
    const codexSnapshot = JSON.parse(await readFile(join(snapshots, 'codex.json'), 'utf8'));
    for (const snapshot of [claudeSnapshot, codexSnapshot]) {
        assert.deepEqual(Object.keys(snapshot).sort(), ['observedAt', 'version', 'windows']);
        assert.equal(snapshot.version, 1);
        assert.ok(Math.abs(snapshot.observedAt - Date.now() / 1000) < 30);
    }
    assert.deepEqual(claudeSnapshot.windows, [{ durationMinutes: 10080, usedPercent: 75, resetsAt: 2000 }]);
    assert.deepEqual(codexSnapshot.windows, [{ durationMinutes: 10080, usedPercent: 20, resetsAt: null }]);
    assert.equal(run(['claude'], '{}').status, 0);
    assert.equal(await readFile(claudePath, 'utf8'), claudeRaw);
    const bad = run(['codex', join(directory, 'missing-codex')]);
    assert.equal(bad.status, 1);
    assert.deepEqual(JSON.parse(await readFile(join(snapshots, 'codex.json'), 'utf8')), codexSnapshot);
});

test('concurrent Claude writes retain the highest usage and never refresh rejected snapshots', async (t) => {
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-ai-order-'));
    t.after(() => rm(directory, { recursive: true, force: true }));
    const env = { ...process.env, FREEDESK_SUPPORT_DIR: directory };
    const root = join(directory, 'ai-usage');
    const file = join(root, 'claude.json');
    const reset = Math.floor(Date.now() / 1000) + 3600;

    function submit(used, resetsAt) {
        const child = spawn(process.execPath, [producer, 'claude'], { env, stdio: ['pipe', 'ignore', 'inherit'] });
        const done = once(child, 'close');
        child.stdin.end(JSON.stringify({ rate_limits: {
            seven_day: { used_percentage: used, resets_at: resetsAt },
        } }));
        return done.then(([status]) => assert.equal(status, 0));
    }

    await submit(59, reset);
    const before = await readFile(file, 'utf8');
    // Hold the same lock across concurrent submissions. The helpers can only
    // publish once this fixture lets go.
    const guard = spawn('/usr/bin/lockf', ['-k', join(root, '.claude.lock'), '/bin/sh',
        '-c', 'printf ready; /bin/cat >/dev/null'], { stdio: ['pipe', 'pipe', 'inherit'] });
    const closed = once(guard, 'close');
    t.after(() => guard.stdin.end());
    await once(guard.stdout, 'data');
    const pending = [60, 92, 61, 62, 80].map((used) => submit(used, reset));
    assert.equal(await readFile(file, 'utf8'), before);
    guard.stdin.end();
    assert.deepEqual(await closed, [0, null]);
    await Promise.all(pending);
    const peak = await readFile(file, 'utf8');
    assert.equal(JSON.parse(peak).windows[0].usedPercent, 92);
    await submit(92, reset);
    await submit(60, reset);
    await submit(60, reset + 1);
    await submit(100, reset - 301);
    await submit(100, null);
    assert.equal(await readFile(file, 'utf8'), peak);

    await submit(93, reset - 1);
    const higher = JSON.parse(await readFile(file, 'utf8'));
    assert.equal(higher.windows[0].usedPercent, 93);
    assert.equal(higher.windows[0].resetsAt, reset);
    await submit(2, reset + 86400);
    const renewed = await readFile(file, 'utf8');
    assert.equal(JSON.parse(renewed).windows[0].usedPercent, 2);
    await submit(100, reset);
    assert.equal(await readFile(file, 'utf8'), renewed);
});

test('Claude equal usage refreshes on new API activity and idle or rejected replay keeps its age', async (t) => {
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-ai-activity-'));
    t.after(() => rm(directory, { recursive: true, force: true }));
    const root = join(directory, 'ai-usage');
    const file = join(root, 'claude.json');
    const activity = join(root, '.claude-activity.json');
    const reset = Math.floor(Date.now() / 1000) + 3600;

    function submit(session, duration, used) {
        const result = spawnSync(process.execPath, [producer, 'claude'], {
            env: { ...process.env, FREEDESK_SUPPORT_DIR: directory }, encoding: 'utf8',
            input: JSON.stringify({
                session_id: session, cost: { total_api_duration_ms: duration },
                rate_limits: used == null ? undefined : { seven_day: { used_percentage: used, resets_at: reset } },
            }),
        });
        assert.equal(result.status, 0, result.stderr);
    }

    submit('first-session', 1000, 92);
    const old = JSON.parse(await readFile(file, 'utf8'));
    old.observedAt -= 2000;
    await writeFile(file, JSON.stringify(old));
    submit('first-session', 1000, 92);
    submit('second-session', 2000, 92);
    submit('first-session', 1100, 60);
    submit('first-session', 1100, 92);
    submit('first-session', 1200, null);
    submit('first-session', 1200, 92);
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), old);

    submit('first-session', 1300, 92);
    const fresh = JSON.parse(await readFile(file, 'utf8'));
    assert.ok(fresh.observedAt > old.observedAt + 1800);
    assert.deepEqual(fresh.windows, old.windows);
    submit('first-session', 1200, 92);
    submit('second-session', 2000, 92);
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), fresh);
    const raw = await readFile(activity, 'utf8');
    assert.ok(!raw.includes('first-session') && !raw.includes('second-session'));
    assert.ok(JSON.parse(raw).every(({ key }) => /^[0-9a-f]{64}$/.test(key)));
    assert.equal((await stat(activity)).mode & 0o777, 0o600);
});

test('Codex times out even when an exited launcher leaves a child holding stdout', { timeout: 17_000 }, async (t) => {
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-ai-codex-timeout-'));
    t.after(() => rm(directory, { recursive: true, force: true }));
    const mock = join(directory, 'mock-codex');
    await writeFile(mock, '#!/bin/sh\n/bin/sleep 20 &\nexit 0\n', { mode: 0o700 });
    const run = spawnSync(process.execPath, [producer, 'codex', mock], {
        env: { ...process.env, FREEDESK_SUPPORT_DIR: directory }, encoding: 'utf8', timeout: 15_000,
    });
    assert.equal(run.status, 1, run.error?.message);
    assert.match(run.stderr, /quota read timed out/);
    assert.deepEqual(await readdir(directory), ['mock-codex']);
});

test('failed LaunchAgent bootstrap removes only the new plist and permits a retry', async (t) => {
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-ai-installer-'));
    t.after(() => rm(directory, { recursive: true, force: true }));
    const label = 'dev.freedesk.producer.codex-usage';
    const stub = join(directory, 'launchctl-fixture');
    const installerCopy = join(directory, 'installer-fixture.sh');
    // Redirect the installer to the fixture paths and a stub launchctl.
    // The actual installer and launchctl are never invoked for installation.
    const script = (await readFile(installer, 'utf8'))
        .replaceAll('/bin/launchctl', '"$FREEDESK_TEST_LAUNCHCTL"')
        .replaceAll('$HOME/', '$FREEDESK_TEST_INSTALL_ROOT/');
    await writeFile(installerCopy, script, { mode: 0o700 });
    await writeFile(stub, '#!/bin/sh\n[ "$1" = bootstrap ] && [ -f "$3" ] || exit 1\nexit "$FREEDESK_TEST_BOOTSTRAP_STATUS"\n',
        { mode: 0o700 });
    await copyFile(producer, join(directory, 'freedesk-ai-usage.mjs'));
    await copyFile(new URL(`./${label}.plist.example`, import.meta.url), join(directory, `${label}.plist.example`));

    const run = (status) => spawnSync(installerCopy, [process.execPath, '/usr/bin/true'], {
        env: {
            ...process.env, FREEDESK_TEST_LAUNCHCTL: stub, FREEDESK_TEST_INSTALL_ROOT: directory,
            FREEDESK_TEST_BOOTSTRAP_STATUS: status, FREEDESK_SUPPORT_DIR: directory,
        }, encoding: 'utf8',
    });
    const agentDir = join(directory, 'Library', 'LaunchAgents');
    const failed = run('1');
    assert.equal(failed.status, 1);
    assert.match(failed.stderr, /bootstrap failed/);
    assert.deepEqual(await readdir(agentDir), []);
    const retried = run('0');
    assert.equal(retried.status, 0, retried.stderr);
    const plist = join(agentDir, `${label}.plist`);
    const installed = await readFile(plist, 'utf8');
    assert.match(run('1').stderr, /job already exists/);
    assert.equal(await readFile(plist, 'utf8'), installed);
});

test('Claude wrapper preserves the original status line with slow and missing producers', async (t) => {
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-ai-wrapper-'));
    t.after(() => rm(directory, { recursive: true, force: true }));
    const slow = join(directory, 'slow.mjs');
    await writeFile(slow, 'await new Promise(resolve => setTimeout(resolve, 3000));\n');
    const value = `{"padding":"${'x'.repeat(200_000)}"}\n\n`;
    for (const [node, script] of [
        [join(directory, 'missing-node'), slow],
        [process.execPath, join(directory, 'missing-script')],
        [process.execPath, slow],
    ]) {
        const result = spawnSync(wrapper, [node, script, '/bin/sh', '-c', '/bin/cat; exit 7'], {
            input: value, encoding: 'utf8', timeout: 1500,
        });
        assert.equal(result.status, 7, result.error?.message);
        assert.equal(result.stdout, value);
        assert.equal(result.stderr, '');
    }
});

test('Orca weekly data keeps its own clock, ignores stale reports and wins over status-line replay', async t => {
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-orca-'));
    t.after(() => rm(directory, { recursive: true }));
    const mock = join(directory, 'orca');
    const env = { ...process.env, FREEDESK_SUPPORT_DIR: directory };
    const now = Date.now();
    const weekly = { usedPercent: 35, windowMinutes: 10080, resetsAt: now + 86400000 };
    const claude = { provider: 'claude', status: 'ok', updatedAt: now - 60000, weekly,
        fableWeekly: { ...weekly, usedPercent: 41 } };
    await writeFile(mock, '#!/bin/sh\n[ "$*" = "account list --json" ] || exit 1\nprintf "%s" "$FIXTURE"\n', { mode: 0o700 });
    const run = (changes = {}) => spawnSync(process.execPath, [producer, 'orca-claude', mock],
        { env: { ...env, FIXTURE: JSON.stringify({ ok: true, result: { rateLimits: { claude: { ...claude, ...changes } } } }) } });
    const read = async () => JSON.parse(await readFile(join(directory, 'ai-usage/claude.json')));
    const replay = used_percentage => spawnSync(process.execPath, [producer, 'claude'], { env,
        input: JSON.stringify({ rate_limits: { seven_day: { used_percentage, resets_at: weekly.resetsAt / 1000 } } }) });
    assert.equal(replay(90).status, 0);
    assert.equal(run().status, 0);
    const saved = await read();
    assert.equal(saved.observedAt, claude.updatedAt / 1000);
    assert.deepEqual(saved.windows, [{ durationMinutes: 10080, usedPercent: 35, resetsAt: weekly.resetsAt / 1000 }]);
    assert.equal(replay(99).status, 0);
    assert.equal(run({ updatedAt: now - 120000, weekly: { ...weekly, usedPercent: 5 } }).status, 0);
    for (const bad of [{ status: 'error' }, { weekly: null }, { updatedAt: now - 1800000 },
        { weekly: { ...weekly, resetsAt: now } }, { weekly: { ...weekly, usedPercent: 101 } }]) {
        assert.equal(run(bad).status, 1);
    }
    assert.deepEqual(await read(), saved);
    assert.equal(run({ updatedAt: now }).status, 0);
    assert.equal((await read()).observedAt, now / 1000);
});
