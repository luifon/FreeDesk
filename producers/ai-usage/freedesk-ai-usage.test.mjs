import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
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
    await submit(100, reset - 1);
    await submit(100, null);
    assert.equal(await readFile(file, 'utf8'), peak);

    await submit(2, reset + 86400);
    const renewed = await readFile(file, 'utf8');
    assert.equal(JSON.parse(renewed).windows[0].usedPercent, 2);
    await submit(100, reset);
    assert.equal(await readFile(file, 'utf8'), renewed);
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
