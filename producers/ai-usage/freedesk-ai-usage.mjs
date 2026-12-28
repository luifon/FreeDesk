import { spawn, spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, unlink, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join, isAbsolute, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath, pathToFileURL } from 'node:url';

const weeklyMinutes = 10080;
const resetTolerance = 300;
const sessionRetention = weeklyMinutes * 60;

function windowReading(durationMinutes, usedPercent, resetsAt) {
    if (!Number.isSafeInteger(durationMinutes) || durationMinutes <= 0 ||
        !Number.isFinite(usedPercent) || usedPercent < 0 || usedPercent > 100) return null;
    return {
        durationMinutes,
        usedPercent,
        resetsAt: Number.isFinite(resetsAt) && resetsAt > 0 ? resetsAt : null,
    };
}

export function claudeWindows(payload) {
    const limits = payload?.rate_limits;
    const weekly = windowReading(weeklyMinutes, limits?.seven_day?.used_percentage, limits?.seven_day?.resets_at);
    return weekly ? [weekly] : [];
}

// Orca timestamps are milliseconds. Polling a cache is not a new observation.
export function orcaClaudeSnapshot(response, now = Date.now()) {
    const quota = response?.result?.rateLimits?.claude;
    const weekly = quota?.weekly;
    if (response?.ok !== true || quota?.provider !== 'claude' || quota.status !== 'ok' ||
        weekly?.windowMinutes !== weeklyMinutes || !Number.isSafeInteger(quota.updatedAt) ||
        quota.updatedAt > now || now - quota.updatedAt >= 1800000 ||
        !Number.isSafeInteger(weekly.resetsAt) || weekly.resetsAt <= now) return null;
    const window = windowReading(weeklyMinutes, weekly.usedPercent, weekly.resetsAt / 1000);
    return window && { version: 1, source: 'orca', observedAt: quota.updatedAt / 1000, windows: [window] };
}

export function codexWindows(payload) {
    const legacy = payload?.rateLimits;
    const bucket = payload?.rateLimitsByLimitId?.codex ??
        (legacy?.limitId == null || legacy.limitId === 'codex' ? legacy : null);
    return [bucket?.primary, bucket?.secondary].flatMap((limit) => {
        const window = windowReading(limit?.windowDurationMins, limit?.usedPercent, limit?.resetsAt);
        return window ? [window] : [];
    });
}

// The CLI owns authentication. Only the documented quota read is sent, on
// a short-lived stdio connection with no account/profile or thread requests.
function readCodexLimits(executable) {
    return new Promise((resolveLimits, reject) => {
        const child = spawn(executable, ['app-server', '--listen', 'stdio://'],
            { detached: true, stdio: ['pipe', 'pipe', 'ignore'] });
        const lines = createInterface({ input: child.stdout });
        const timeout = setTimeout(() => finish(new Error('Codex quota read timed out'), null, true), 12_000);
        let finished = false;

        function signalGroup(signal) {
            if (!child.pid) return false;
            try { return process.kill(-child.pid, signal); }
            catch { return false; }
        }

        function finish(error, result, timedOut = false) {
            if (finished) return;
            finished = true;
            clearTimeout(timeout);
            lines.close();
            // A descendant can keep stdout open after the launcher exits.
            child.stdout.destroy();
            child.unref();
            if (timedOut) {
                signalGroup('SIGKILL');
                child.stdin.destroy();
            } else {
                child.stdin.end();
                if (signalGroup(0)) {
                    const killTimeout = setTimeout(() => signalGroup('SIGKILL'), 1000);
                    child.once('close', () => {
                        if (!signalGroup(0)) clearTimeout(killTimeout);
                    });
                }
            }
            if (error) reject(error);
            else resolveLimits(result);
        }

        function send(message) {
            child.stdin.write(`${JSON.stringify(message)}\n`);
        }

        child.on('error', () => finish(new Error('Could not start Codex app-server')));
        child.on('close', (code) => {
            const detail = code === 127 ? 'Codex executable or its interpreter was not found in the job PATH'
                : 'Codex app-server exited before returning quotas';
            finish(new Error(detail));
        });
        // On an early exit, wait for close to report the status rather
        // than racing it with EPIPE from the initialization write.
        child.stdin.on('error', (error) => {
            if (error.code !== 'EPIPE') finish(new Error('Codex app-server closed its input'));
        });

        lines.on('line', (line) => {
            let message;
            try { message = JSON.parse(line); }
            catch { return; }
            if (message?.id === 1) {
                if (!message.result || message.error) return finish(new Error('Codex initialization failed'));
                send({ method: 'initialized' });
                send({ id: 2, method: 'account/rateLimits/read' });
            }
            if (message?.id === 2) {
                if (!message.result || message.error) return finish(new Error('Codex quota read failed'));
                finish(null, message.result);
            }
        });
        send({ id: 1, method: 'initialize', params: {
            clientInfo: { name: 'freedesk_ai_usage', title: 'FreeDesk AI usage', version: '1.0.0' },
        } });
    });
}

function usageDirectory() {
    const override = process.env.FREEDESK_SUPPORT_DIR;
    const support = override && isAbsolute(override) ? override : join(homedir(), 'Library/Application Support/FreeDesk');
    return join(support, 'ai-usage');
}

async function publishSnapshot(provider, snapshot) {
    const directory = usageDirectory();
    await mkdir(directory, { recursive: true, mode: 0o700 });
    // Keep the lock inode between runs. The kernel releases the lock even
    // when a writer crashes, and the compare and rename share the lock.
    const publish = spawnSync('/usr/bin/lockf', ['-k', '-t', '5', join(directory, `.${provider}.lock`),
        process.execPath, fileURLToPath(import.meta.url), '--publish', provider],
    { input: JSON.stringify(snapshot), stdio: ['pipe', 'ignore', 'ignore'] });
    if (publish.status !== 0) throw new Error('Could not publish FreeDesk quota snapshot');
}

function shouldPublish(provider, current, incoming, activeSession) {
    if (current?.version !== 1 || !Number.isFinite(current.observedAt) ||
        current.observedAt > Date.now() / 1000 + 60) return true;
    if (provider !== 'claude') return incoming.observedAt >= current.observedAt;
    // A cached status line from an older session must never supersede Orca.
    // The first switch also corrects inflated values and replay timestamps.
    if (incoming.source === 'orca') return current.source !== 'orca' ||
        incoming.observedAt > current.observedAt;
    if (current.source === 'orca') return false;
    const previous = current.windows?.find?.((window) => window?.durationMinutes === weeklyMinutes);
    if (!previous || !Number.isFinite(previous.usedPercent)) return true;
    const next = incoming.windows[0];
    // A later reset beyond the tolerance identifies a new window. Keep the
    // first date for the same window so small shifts cannot accumulate.
    if (previous.resetsAt > 0) {
        if (next.resetsAt == null || next.resetsAt < previous.resetsAt - resetTolerance) return false;
        if (next.resetsAt > previous.resetsAt + resetTolerance) return true;
        next.resetsAt = previous.resetsAt;
    }
    if (next.resetsAt && !previous.resetsAt) {
        // A newly supplied date can confirm the current window or establish
        // a new one beyond the maximum reset horizon of the undated sample.
        return next.usedPercent >= previous.usedPercent ||
            next.resetsAt > current.observedAt + sessionRetention;
    }
    if (next.usedPercent > previous.usedPercent) return true;
    return next.usedPercent === previous.usedPercent && activeSession &&
        incoming.observedAt > current.observedAt &&
        (next.resetsAt == null || next.resetsAt > incoming.observedAt);
}

async function readLocalJSON(file) {
    try { return JSON.parse(await readFile(file, 'utf8')); }
    catch (error) {
        if (error.code !== 'ENOENT' && !(error instanceof SyntaxError)) throw error;
        return null;
    }
}

async function replaceJSON(file, value) {
    const temp = `${file}-${randomUUID()}.tmp`;
    try {
        await writeFile(temp, JSON.stringify(value) + '\n',
            { flag: 'wx', mode: 0o600 });
        await rename(temp, file);
    } finally {
        await unlink(temp).catch((error) => { if (error.code !== 'ENOENT') throw error; });
    }
}

function claudeProgress(payload) {
    const id = payload?.session_id;
    const duration = payload?.cost?.total_api_duration_ms;
    if (typeof id !== 'string' || !id || !Number.isSafeInteger(duration) || duration < 0) return null;
    return { key: createHash('sha256').update(id).digest('hex'), duration };
}

async function recordClaudeProgress(directory, progress, observedAt) {
    if (!progress) return false;
    const file = join(directory, '.claude-activity.json');
    const stored = await readLocalJSON(file);
    const sessions = Array.isArray(stored) ? stored.filter((entry) =>
        entry?.observedAt >= observedAt - sessionRetention && entry.observedAt <= observedAt + 60) : [];
    const previous = sessions.find(({ key }) => key === progress.key);
    if (previous && (progress.duration <= previous.duration || observedAt < previous.observedAt)) return false;
    const next = [{ ...progress, observedAt }, ...sessions.filter(({ key }) => key !== progress.key)];
    await replaceJSON(file, next.slice(0, 128));
    return previous != null;
}

// Runs under lockf. Consume activity even if the window is missing or
// rejected so replaying the same API counter cannot refresh a later sample.
async function writeSnapshot(provider, { progress, ...snapshot }) {
    const directory = usageDirectory();
    const activeSession = provider === 'claude' &&
        await recordClaudeProgress(directory, progress, snapshot.observedAt);
    if (!snapshot.windows.length) return;
    const file = join(directory, `${provider}.json`);
    const current = await readLocalJSON(file);
    if (shouldPublish(provider, current, snapshot, activeSession)) await replaceJSON(file, snapshot);
}

async function readJSON() {
    const chunks = [];
    for await (const chunk of process.stdin) chunks.push(chunk);
    return JSON.parse(Buffer.concat(chunks));
}

async function main() {
    const [provider, executable = 'codex', ...extra] = process.argv.slice(2);
    if (provider === '--publish' && ['claude', 'codex'].includes(executable) && !extra.length) {
        await writeSnapshot(executable, await readJSON());
        return;
    }
    if (provider === 'orca-claude' && executable && isAbsolute(executable) && !extra.length) {
        const result = spawnSync(executable, ['account', 'list', '--json'],
            { encoding: 'utf8', timeout: 12000, stdio: ['ignore', 'pipe', 'ignore'] });
        let snapshot;
        if (result.status === 0) {
            try { snapshot = orcaClaudeSnapshot(JSON.parse(result.stdout)); }
            catch { /* Never log raw account information. */ }
        }
        if (!snapshot) throw new Error('No fresh Orca Claude weekly quota');
        return publishSnapshot('claude', snapshot);
    }
    if (extra.length || !['claude', 'codex'].includes(provider) ||
        (provider === 'claude' && process.argv.length !== 3)) {
        throw new Error('Usage: node freedesk-ai-usage.mjs claude | codex [codex executable]');
    }
    const observedAt = Date.now() / 1000;
    let windows;
    let progress;
    if (provider === 'claude') {
        try {
            const payload = await readJSON();
            windows = claudeWindows(payload);
            progress = claudeProgress(payload);
        } catch {
            throw new Error('Could not read Claude Code status-line JSON');
        }
        // The status line can run before a provider has returned quotas.
        if (!windows.length && !progress) return;
    } else {
        windows = codexWindows(await readCodexLimits(executable));
        if (!windows.length) throw new Error('Codex returned no usable quota windows');
    }
    await publishSnapshot(provider, { version: 1, observedAt, windows, progress });
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
    main().catch((error) => {
        console.error(error.message);
        process.exitCode = 1;
    });
}
