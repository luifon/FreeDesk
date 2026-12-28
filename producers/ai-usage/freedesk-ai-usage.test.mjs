import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';
import { claudeWindows, codexWindows } from './freedesk-ai-usage.mjs';

const producer = fileURLToPath(new URL('./freedesk-ai-usage.mjs', import.meta.url));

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
    const directory = await mkdtemp(join(tmpdir(), 'freedesk-ai-usage-'));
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

    const run = (args, input) => spawnSync(process.execPath, [producer, ...args], {
        env: { ...process.env, FREEDESK_SUPPORT_DIR: directory },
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
    assert.deepEqual((await readdir(snapshots)).sort(), ['claude.json', 'codex.json']);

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
