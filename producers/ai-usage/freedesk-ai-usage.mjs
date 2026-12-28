import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdir, rename, unlink, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join, isAbsolute, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';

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
    const weekly = windowReading(10080, limits?.seven_day?.used_percentage, limits?.seven_day?.resets_at);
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
        child.on('close', () => finish(new Error('Codex app-server exited before returning quotas')));
        child.stdin.on('error', () => finish(new Error('Codex app-server closed its input')));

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

async function writeSnapshot(provider, observedAt, windows) {
    const directory = usageDirectory();
    await mkdir(directory, { recursive: true, mode: 0o700 });
    const file = join(directory, `${provider}.json`);
    const temp = join(directory, `.${provider}-${randomUUID()}.tmp`);
    try {
        await writeFile(temp, JSON.stringify({ version: 1, observedAt, windows }) + '\n',
            { flag: 'wx', mode: 0o600 });
        await rename(temp, file);
    } finally {
        await unlink(temp).catch((error) => { if (error.code !== 'ENOENT') throw error; });
    }
}

async function main() {
    const [provider, executable = 'codex', ...extra] = process.argv.slice(2);
    if (extra.length || !['claude', 'codex'].includes(provider) ||
        (provider === 'claude' && process.argv.length !== 3)) {
        throw new Error('Usage: node freedesk-ai-usage.mjs claude | codex [codex executable]');
    }
    const observedAt = Date.now() / 1000;
    let windows;
    if (provider === 'claude') {
        try {
            const chunks = [];
            for await (const chunk of process.stdin) chunks.push(chunk);
            windows = claudeWindows(JSON.parse(Buffer.concat(chunks)));
        } catch {
            throw new Error('Could not read Claude Code status-line JSON');
        }
        // The status line can run before a provider has returned quotas.
        if (!windows.length) return;
    } else {
        windows = codexWindows(await readCodexLimits(executable));
        if (!windows.length) throw new Error('Codex returned no usable quota windows');
    }
    try { await writeSnapshot(provider, observedAt, windows); }
    catch { throw new Error('Could not write FreeDesk quota snapshot'); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
    main().catch((error) => {
        console.error(error.message);
        process.exitCode = 1;
    });
}
