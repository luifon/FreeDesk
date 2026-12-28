import { spawn, spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, unlink, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join, isAbsolute, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath, pathToFileURL } from 'node:url';

const weeklyMinutes = 10080;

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
            { stdio: ['pipe', 'pipe', 'ignore'] });
        const lines = createInterface({ input: child.stdout });
        const timeout = setTimeout(() => finish(new Error('Codex quota read timed out')), 12_000);
        let finished = false;

        function finish(error, result) {
            if (finished) return;
            finished = true;
            clearTimeout(timeout);
            lines.close();
            child.stdout.resume();
            child.stdin.end();
            const killTimeout = setTimeout(() => child.kill('SIGKILL'), 1000);
            killTimeout.unref();
            child.once('close', () => clearTimeout(killTimeout));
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

function shouldPublish(provider, current, incoming) {
    if (current?.version !== 1 || !Number.isFinite(current.observedAt) ||
        current.observedAt > Date.now() / 1000 + 60) return true;
    if (provider !== 'claude') return incoming.observedAt >= current.observedAt;
    const previous = current.windows?.find?.((window) => window?.durationMinutes === weeklyMinutes);
    if (!previous || !Number.isFinite(previous.usedPercent)) return true;
    const next = incoming.windows[0];
    // A later reset identifies a new window, including a reset that occurred
    // early. With equal or unknown resets, usage must not roll backwards.
    if (previous.resetsAt > 0) {
        if (!(next.resetsAt >= previous.resetsAt)) return false;
        if (next.resetsAt > previous.resetsAt) return true;
    }
    if (next.resetsAt && !previous.resetsAt) {
        // A newly supplied date can confirm the current window or establish
        // a new one beyond the maximum reset horizon of the undated sample.
        return next.usedPercent >= previous.usedPercent ||
            next.resetsAt > current.observedAt + weeklyMinutes * 60;
    }
    // Repeated Claude status-line refreshes do not prove a fresh sample.
    return next.usedPercent > previous.usedPercent;
}

// The private --publish entry point is invoked by lockf after acquiring the
// provider lock. Its stdin contains only the already normalized snapshot.
async function writeSnapshot(provider, snapshot) {
    const directory = usageDirectory();
    const file = join(directory, `${provider}.json`);
    let current;
    try { current = JSON.parse(await readFile(file, 'utf8')); }
    catch (error) {
        if (error.code !== 'ENOENT' && !(error instanceof SyntaxError)) throw error;
    }
    if (!shouldPublish(provider, current, snapshot)) return;
    const temp = join(directory, `.${provider}-${randomUUID()}.tmp`);
    try {
        await writeFile(temp, JSON.stringify(snapshot) + '\n',
            { flag: 'wx', mode: 0o600 });
        await rename(temp, file);
    } finally {
        await unlink(temp).catch((error) => { if (error.code !== 'ENOENT') throw error; });
    }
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
    if (extra.length || !['claude', 'codex'].includes(provider) ||
        (provider === 'claude' && process.argv.length !== 3)) {
        throw new Error('Usage: node freedesk-ai-usage.mjs claude | codex [codex executable]');
    }
    const observedAt = Date.now() / 1000;
    let windows;
    if (provider === 'claude') {
        try {
            windows = claudeWindows(await readJSON());
        } catch {
            throw new Error('Could not read Claude Code status-line JSON');
        }
        // The status line can run before a provider has returned quotas.
        if (!windows.length) return;
    } else {
        windows = codexWindows(await readCodexLimits(executable));
        if (!windows.length) throw new Error('Codex returned no usable quota windows');
    }
    await publishSnapshot(provider, { version: 1, observedAt, windows });
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
    main().catch((error) => {
        console.error(error.message);
        process.exitCode = 1;
    });
}
