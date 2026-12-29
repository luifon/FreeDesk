#!/usr/bin/env node
// freedesk-agents-emit: the producer of the FreeDesk "agents" widget (a
// file-fed `list` widget, freedesk.widget/1). It lists the coding-agent
// sessions in Orca (orca.dev) that wait for you, read through Orca's
// command-line tool. Installed by producers/agents/install.sh; see
// producers/agents/README.md.
//
// Commands:
//   freedesk-agents-emit.mjs watch                    poll Orca every pollSeconds (launchd job)
//   freedesk-agents-emit.mjs [emit]                   one poll
//   freedesk-agents-emit.mjs clear <itemId> <version> clear the row the user saw
//   freedesk-agents-emit.mjs open <itemId>            open the session in Orca
// FreeDesk runs clear and open through the actions "agents.clear" and
// "agents.open" in its config.json.
//
// Without Orca's command-line tool (Orca not installed), every poll writes a
// widget that says so and how to set it up; the list fills at the first poll
// after Orca is installed.
//
// Identity. A session is one Orca worktree instance: the item id and the
// state key are Orca's identity key ("wt2:<host>:<instanceId>"), and Orca
// commands select it with "identity:<key>". A worktree created again at the
// same path has a new instance id, so it is a new session: it does not get
// the old session's clear, and a clear of the old row cannot reach it.
//
// What is listed: unarchived main sessions that wait on the user, minus the
// hide list. Child workspaces and workspaces with only worker agents are excluded.
//   needs approval  Orca status "permission"
//   unread          Orca's unread flag
//   interrupted     an agent was interrupted
//   finished        this producer saw the session working and then stopped,
//                   and the session was not the one shown in Orca then
//
// Order of events. Every poll and every clear takes the next number of one
// counter (`seq`) in the state file, under the lock, before the poll reads
// Orca. All ordering uses these numbers; no Orca time and no clock time is
// compared. A poll that sees status "working" records `workingSeq`; the next
// poll that sees the session not working records a stop (`stopSeq`) and the
// working poll that came before it (`stopWorkingSeq`).
//
// Clear. A cleared session is listed again ONLY when this producer saw it
// working at a poll that started after the clear (stopWorkingSeq > clear.seq)
// and then saw it stop. A changed prompt, pane, Orca time or unread flag never
// lists it again. Polls run every 10 seconds (agents-config.json "pollSeconds").
// When a poll spans a clear and sees work on that row, a fresh poll checks it
// immediately. A turn that ends before any post-clear poll sees it can be missed.
// The row's version is its stopSeq. "clear" refuses when the session stopped
// again after the user saw the row (the version differs), so a newer turn
// is never hidden by a click on an older row. "clear" first records the clear
// in the state file and rewrites the widget (under the lock), then marks the
// session read in Orca; if Orca refuses, it removes that clear again.
//
// Files (all in ~/Library/Application Support/FreeDesk/, or in the folder
// that FREEDESK_SUPPORT_DIR names, as for FreeDesk itself):
//   widgets/agents.widget.json   output (temp file + rename)
//   producers/agents-state.json  counter, sessions, clears, last Orca reading
//   agents-config.json           { "hide": ["<name>" or "<project>/<name>"], "pollSeconds": 10 }
// Times in the widget (changedAt, "stopped hh:mm") are clock times for
// display and for FreeDesk's own dismissal only.
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFile } from "node:child_process";
import { pathToFileURL } from "node:url";
import { withLock } from "./freedesk-producer-lock.mjs";

export const ORCA_BUNDLE_ID = "com.stablyai.orca";
export const STATE_VERSION = 2;
export const MAX_ROWS = 500;          // FreeDesk shows at most 500 list items
const STALE_AFTER_S = 120;
const REWRITE_AFTER_MS = 60_000;      // rewrite an unchanged widget this often (asOf)
const FORGET_AFTER_POLLS = 30 * 24 * 360;   // about 30 days at one poll per 10 s
const SNAPSHOT_VERSION = 1;

export function paths(home = os.homedir(), env = process.env) {
  const override = env.FREEDESK_SUPPORT_DIR;
  const fd = override && path.isAbsolute(override) ? override : path.join(home, "Library/Application Support/FreeDesk");
  return {
    fd,
    widget: path.join(fd, "widgets/agents.widget.json"),
    state: path.join(fd, "producers/agents-state.json"),
    config: path.join(fd, "agents-config.json"),
    lock: path.join(fd, "producers/agents.lock"),
  };
}

const log = (m) => console.log(`${new Date().toISOString()} agents: ${m}`);

// ---------- pure logic (tested in freedesk-agents-emit.test.mjs) ----------

function parentWorkspaceOf(w) {
  return w.parentWorkspaceKey ?? w.workspaceLineage?.parentWorkspaceKey ?? w.parentWorktreeId
    ?? w.crossStoreParent?.parent?.workspaceKey ?? w.parent?.selector;
}

const mainAgents = (w) => (w.agents || []).filter((a) => !a.parentPaneKey);

export function isMain(w) {
  return w.isArchived !== true && !parentWorkspaceOf(w)
    && (!w.agents?.length || mainAgents(w).length > 0);
}

function statusOf(w) {
  const agents = mainAgents(w);
  if (agents.length === (w.agents?.length ?? 0)) return w.status;
  // Orca's worktree summary ranks an approval above working.
  if (agents.some((a) => ["blocked", "waiting", "permission"].includes(a.state))) return "permission";
  if (agents.some((a) => a.state === "working")) return "working";
  return "inactive";
}

export const projectOf = (w) => w.repo || path.basename(w.path || "") || "session";
export const nameOf = (w) => w.displayName || (w.branch || "").replace(/^refs\/heads\//, "") || path.basename(w.path || "") || projectOf(w);

/// The session key: Orca's identity key, else the worktree id with the
/// instance id.
export function keyOf(w) {
  if (w.identity?.key) return w.identity.key;
  return `${w.worktreeId}|${w.worktreeInstanceId ?? ""}`;
}

/// The Orca selector for a session.
export function selectorOf(w) {
  if (w.address !== undefined) return w.address?.worktree ?? null;
  if (w.worktreeId?.startsWith("folder:")) return w.worktreeId;
  return w.identity?.key ? `identity:${w.identity.key}` : `id:${w.worktreeId}`;
}

function workspaceArgs(w) {
  const selector = selectorOf(w);
  if (!selector) throw new Error("Orca did not provide an address for this workspace");
  return ["--worktree", selector, ...environmentArgs(w)];
}

function environmentArgs(w) {
  return w.address?.environment ? ["--environment", w.address.environment] : [];
}

/// True when the hide list names this session: "<name>" for any project, or
/// "<project>/<name>".
export function isHidden(w, hide) {
  const name = nameOf(w).toLowerCase();
  const full = `${projectOf(w)}/${nameOf(w)}`.toLowerCase();
  return hide.some((h) => {
    const x = String(h).trim().toLowerCase();
    return x !== "" && (x === name || x === full);
  });
}

/// The fields of one Orca row that the widget needs (no prompts or answers).
export function trim(w) {
  return {
    worktreeId: w.worktreeId, worktreeInstanceId: w.worktreeInstanceId ?? null,
    identity: w.identity?.key ? { key: w.identity.key } : null,
    address: w.address === undefined ? undefined : w.address && {
      worktree: w.address.worktree, environment: w.address.environment,
    },
    bot: w.bot, botHome: w.botHome === true,
    repo: w.repo, path: w.path, branch: w.branch, displayName: w.displayName,
    parentWorktreeId: w.parentWorktreeId ?? null, childWorktreeIds: w.childWorktreeIds || [],
    isArchived: w.isArchived === true, isActive: w.isActive === true, unread: w.unread === true,
    status: statusOf(w), lastActivityAt: w.lastActivityAt ?? null,
    agents: mainAgents(w).map((a) => ({
      state: a.state, agentType: a.agentType, interrupted: a.interrupted === true,
      stateStartedAt: a.stateStartedAt ?? null, paneKey: a.paneKey,
    })),
  };
}

/// A clock time for the label of a session's last stop when this producer
/// did not see the stop itself (first reading): Orca's latest agent state
/// time, else its last activity. Used for display only.
export function labelTime(w, now) {
  let t = null;
  for (const a of mainAgents(w)) if (a.state !== "working" && typeof a.stateStartedAt === "number" && (t === null || a.stateStartedAt > t)) t = a.stateStartedAt;
  t ??= typeof w.lastActivityAt === "number" ? w.lastActivityAt : now;
  return Math.min(t, now);
}

export function emptyState() {
  return { version: STATE_VERSION, seq: 0, sessions: {}, last: [] };
}

/// Upgrades a state file of the first version (keyed by worktreeId, with
/// clock times). Its clears are kept as clears made before the first poll of
/// the new version, so those sessions stay cleared until they work again.
export function migrate(raw) {
  if (raw?.version === STATE_VERSION) return raw;
  const s = emptyState();
  s.legacyClears = {};
  for (const [id, v] of Object.entries(raw?.sessions || {})) {
    if (v?.clearedAt != null && (v.stoppedAt ?? 0) <= v.clearedAt) s.legacyClears[id] = v.clearedAt;
  }
  return s;
}

/// Advances the state for one poll numbered `seq` (already taken from the
/// counter) at clock time `now`. Returns a new state.
export function advance(state, worktrees, seq, now) {
  const prev = state.sessions || {};
  const sessions = {};
  const legacy = { ...(state.legacyClears || {}) };
  for (const w of worktrees) {
    if (!isMain(w)) continue;
    const key = keyOf(w);
    const p = prev[key];
    const working = statusOf(w) === "working";
    let s;
    if (!p) {
      s = { working, workingSeq: working ? seq : null, stopSeq: working ? null : seq,
            stopWall: working ? null : labelTime(w, now), stopWorkingSeq: null, finished: false, clear: null };
      if (legacy[w.worktreeId] != null) {
        s.clear = { seq, wall: legacy[w.worktreeId], version: String(s.stopSeq) };
        delete legacy[w.worktreeId];
      }
    } else {
      s = { ...p };
      if (working) {
        s.working = true;
        s.workingSeq = seq;
        s.finished = false;
      } else if (p.working) {
        s.working = false;
        s.stopSeq = seq;
        s.stopWall = now;
        s.stopWorkingSeq = p.workingSeq;
        s.finished = w.isActive !== true;
      }
    }
    if (w.isActive === true) s.finished = false;
    s.seenSeq = seq;
    sessions[key] = s;
  }
  // Keep sessions missing from this reading (Orca can omit a host for a
  // while); forget them after about 30 days of polls.
  for (const [key, s] of Object.entries(prev)) {
    if (!(key in sessions) && seq - (s.seenSeq ?? 0) < FORGET_AFTER_POLLS) sessions[key] = s;
  }
  // Keep worker IDs for the counts when Clear redraws from the last reading.
  const last = worktrees.map((w) => isMain(w) ? trim(w) : {
    worktreeId: w.worktreeId, parentWorkspaceKey: parentWorkspaceOf(w), isArchived: w.isArchived,
    agents: (w.agents || []).filter((a) => a.parentPaneKey).map((a) => ({ parentPaneKey: a.parentPaneKey })),
  });
  const out = { version: STATE_VERSION, snapshotVersion: SNAPSHOT_VERSION, seq: Math.max(state.seq || 0, seq), sessions, last };
  if (Object.keys(legacy).length) out.legacyClears = legacy;
  return out;
}

/// True while a clear covers the session's current state.
export function isCleared(s) {
  if (!s?.clear) return false;
  const workedAfter = s.stopWorkingSeq != null && s.stopWorkingSeq > s.clear.seq;
  return !(workedAfter && s.stopSeq > s.clear.seq);
}

/// Why the session waits on the user, or null.
export function waitingState(w, s) {
  const status = statusOf(w);
  if (status === "working") return null;
  if (status === "permission") return "needs approval";
  if (w.unread === true) return "unread";
  if (mainAgents(w).some((a) => a.interrupted === true)) return "interrupted";
  if (s?.finished) return "finished";
  return null;
}

/// The row's version: the observation number of the stop it shows.
export const versionOf = (s) => String(s?.stopSeq ?? 0);

/// The clock time FreeDesk compares with its dismissal. A row that shows
/// while a clear exists (it worked after the clear, or it is a newer stop
/// than the cleared row) must be later than that dismissal, whatever the
/// clock did since.
export function changedAtOf(s, now) {
  const stop = s?.stopWall ?? now;
  return s?.clear ? Math.max(stop, s.clear.wall + 1000) : stop;
}

const iso = (ms) => new Date(ms).toISOString();

function workerCounts(worktrees, main) {
  const parents = new Map();
  const paneOwners = new Map();
  const byParent = new Map();
  const present = new Set(worktrees.map((w) => w.worktreeId));
  for (const w of main) {
    parents.set(w.worktreeId, w);
    const selector = selectorOf(w);
    if (selector) parents.set(selector, w);
    for (const a of mainAgents(w)) if (a.paneKey) paneOwners.set(a.paneKey, w);
    byParent.set(w, new Set((w.childWorktreeIds || []).filter((id) => present.has(id))));
  }
  for (const w of worktrees) {
    if (byParent.has(w)) continue;
    const parent = parents.get(parentWorkspaceOf(w));
    if (parent) {
      byParent.get(parent).add(w.worktreeId);
    } else {
      for (const a of w.agents || []) byParent.get(paneOwners.get(a.parentPaneKey))?.add(w.worktreeId);
    }
  }
  return byParent;
}

function clock(ms, now) {
  const d = new Date(ms);
  const sameDay = new Date(now).toDateString() === d.toDateString();
  const hm = d.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
  return sameDay ? hm : `${d.toLocaleDateString("en-GB", { weekday: "short", day: "numeric", month: "short" })} ${hm}`;
}

/// The widget document for an Orca reading and the state after it.
export function buildWidget(worktrees, state, hide, now) {
  const main = worktrees.filter(isMain);
  const workersByParent = workerCounts(worktrees, main);
  const rows = [];
  const hidden = [];
  const working = [];
  for (const w of main) {
    if (isHidden(w, hide)) { hidden.push(nameOf(w)); continue; }
    if (statusOf(w) === "working") { working.push(`${projectOf(w)}/${nameOf(w)}`); continue; }
    const s = state.sessions?.[keyOf(w)];
    const st = waitingState(w, s);
    if (!st || isCleared(s)) continue;
    rows.push({ w, s, st });
  }
  // Needs approval first, then the latest stop first (observation order).
  rows.sort((a, b) => (a.st === "needs approval" ? 0 : 1) - (b.st === "needs approval" ? 0 : 1)
    || (b.s?.stopSeq ?? 0) - (a.s?.stopSeq ?? 0));
  const approvals = rows.filter((r) => r.st === "needs approval").length;
  const items = rows.slice(0, MAX_ROWS).map(({ w, s, st }) => {
    const engine = mainAgents(w).at(-1)?.agentType || "";
    const workers = workersByParent.get(w).size;
    const meta = [projectOf(w), engine, workers ? `${workers} worker${workers === 1 ? "" : "s"}` : "no workers",
      `stopped ${clock(s?.stopWall ?? now, now)}`].filter(Boolean).join(" · ");
    return {
      id: keyOf(w),
      version: versionOf(s),
      changedAt: iso(changedAtOf(s, now)),
      title: nameOf(w),
      meta,
      badge: { text: st, level: st === "needs approval" ? "bad" : "warn" },
      open: { action: "agents.open" },
      actions: [{ id: "agents.clear", label: "Clear", dismiss: true }],
    };
  });
  const n = rows.length;
  const note = [
    `Hidden by your list: ${hidden.length ? hidden.join(", ") : "none"}.`,
    `Working now (not listed): ${working.length ? working.join(", ") : "none"}.`,
    "A click on a row opens that session in Orca. Clear marks it read in Orca; it returns only after it works and stops again.",
  ];
  if (n > MAX_ROWS) note.unshift(`The first ${MAX_ROWS} of ${n} are listed.`);
  return {
    format: "freedesk.widget/1",
    id: "agents",
    title: "Agents",
    asOf: iso(now),
    staleAfter: STALE_AFTER_S,
    tile: { kind: "text", label: "Agents", value: `${n} waiting`, ...(n ? { level: approvals ? "bad" : "warn" } : {}) },
    panel: {
      kind: "list",
      header: `${n} waiting · main sessions only`,
      empty: "All main sessions clear. Worker sessions are excluded.",
      groups: [{ items }],
      note: note.join(" "),
    },
  };
}

/// Records a clear of `key` at the version the user saw. Returns
/// { state, clear } or throws when the row changed.
export function recordClear(state, key, version, now) {
  const s = state.sessions?.[key];
  if (!s) throw new Error("this session is no longer in Orca's list");
  if (versionOf(s) !== String(version)) throw new Error("the session stopped again after this row was shown; the list now shows the new stop");
  if (isCleared(s)) throw new Error("this row is already cleared");
  const seq = (state.seq || 0) + 1;
  const clear = { seq, wall: now, version: String(version) };
  return {
    state: { ...state, seq, sessions: { ...state.sessions, [key]: { ...s, clear } } },
    clear,
  };
}

/// Removes a clear again (Orca refused to mark the session read), when it is
/// still the same clear.
export function undoClear(state, key, clear, previousClear = null) {
  const s = state.sessions?.[key];
  if (!s?.clear || s.clear.seq !== clear.seq) return state;
  return { ...state, sessions: { ...state.sessions, [key]: { ...s, clear: previousClear } } };
}

/// The document without asOf, to tell whether a rewrite is needed.
export const contentOf = (doc) => JSON.stringify({ ...doc, asOf: null });

// ---------- files, Orca ----------

export function readJson(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) {
    if (e.code === "ENOENT") return fallback;
    throw new Error(`cannot read ${file}: ${e.message}`);
  }
}

export function writeJsonAtomic(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.tmp`;
  try {
    fs.writeFileSync(tmp, JSON.stringify(value, null, 2) + "\n");
    fs.renameSync(tmp, file);
  } catch (e) {
    try { fs.rmSync(tmp, { force: true }); } catch {}
    throw e;
  }
}

export function readConfig(file) {
  const c = readJson(file, {});
  return {
    hide: Array.isArray(c.hide) ? c.hide.filter((x) => typeof x === "string") : [],
    pollSeconds: Number.isFinite(c.pollSeconds) && c.pollSeconds >= 3 ? c.pollSeconds : 10,
  };
}

/// Orca's command-line tool: ORCA_BIN, the tool inside Orca.app (in
/// /Applications or ~/Applications), then `orca` in the usual folders and in
/// PATH. null when none exists (Orca is not installed).
/// A file this process may run (not only one that exists).
export function isExecutable(p) {
  try {
    fs.accessSync(p, fs.constants.X_OK);
    return fs.statSync(p).isFile();
  } catch { return false; }
}

export function orcaPath(env = process.env, home = os.homedir(), exists = isExecutable) {
  const candidates = [
    env.ORCA_BIN,
    "/Applications/Orca.app/Contents/Resources/bin/orca",
    path.join(home, "Applications/Orca.app/Contents/Resources/bin/orca"),
    "/usr/local/bin/orca", "/opt/homebrew/bin/orca", path.join(home, ".local/bin/orca"),
    ...(env.PATH || "").split(":").filter((d) => path.isAbsolute(d)).map((d) => path.join(d, "orca")),
  ];
  for (const p of candidates) if (p && exists(p)) return p;
  return null;
}

/// The message of the widget while Orca is not installed.
export const NO_ORCA = {
  tile: "needs Orca",
  empty: "Orca is not installed. This widget lists the coding-agent sessions in Orca that wait for you.",
  note: "To set it up: install Orca from orca.dev and open it once. This producer looks for Orca's command-line tool "
    + "in /Applications/Orca.app (or ~/Applications/Orca.app); the list fills at the next poll, within 10 seconds. "
    + "Details: producers/agents/README.md in the FreeDesk repository.",
};

/// The widget document while Orca is not installed.
export function noOrcaWidget(now) {
  return {
    format: "freedesk.widget/1",
    id: "agents",
    title: "Agents",
    asOf: iso(now),
    staleAfter: STALE_AFTER_S,
    tile: { kind: "text", label: "Agents", value: NO_ORCA.tile, level: "warn" },
    panel: { kind: "list", header: "Orca not found", empty: NO_ORCA.empty, groups: [], note: NO_ORCA.note },
  };
}

function requireOrca(findOrca = orcaPath) {
  const p = findOrca();
  if (!p) throw new Error("Orca is not installed (orca.dev)");
  return p;
}

/// Only shown before we have a usable snapshot.
export function orcaErrorWidget(message, now) {
  return {
    format: "freedesk.widget/1",
    id: "agents",
    title: "Agents",
    asOf: iso(now),
    staleAfter: STALE_AFTER_S,
    tile: { kind: "text", label: "Agents", value: "Orca error", level: "bad" },
    panel: {
      kind: "list", header: "Orca did not give the list", groups: [],
      empty: "Waiting for the first Orca reading.",
      note: message + ". Retrying automatically.",
    },
  };
}

export function run(program, args, timeoutMs) {
  return new Promise((resolve) => {
    const child = execFile(program, args, { maxBuffer: 64 * 1024 * 1024 }, (err, stdout, stderr) => {
      clearTimeout(timer);
      resolve({ ok: !err, code: err?.code ?? 0, stdout: String(stdout), stderr: String(stderr), error: err });
    });
    // The tool can exit while a descendant still holds its output pipes.
    // Bound the entire read, including that wait, without signalling descendants.
    const timer = setTimeout(() => {
      const sent = child.exitCode === null && child.signalCode === null && child.kill("SIGTERM");
      child.stdout?.destroy();
      child.stderr?.destroy();
      const error = Object.assign(new Error("Orca timed out"), {
        code: "ETIMEDOUT", signal: sent ? "SIGTERM" : child.signalCode,
      });
      resolve({ ok: false, timedOut: true, code: error.code, stdout: "", stderr: "", error, exit: child.exitCode });
    }, timeoutMs);
  });
}

/// The first useful line of a failed command, for FreeDesk's item status.
export function failureLine(r) {
  let text = r.stderr.trim() || r.stdout.trim();
  try {
    const j = JSON.parse(r.stdout);
    if (j?.error?.message) text = j.error.message;
  } catch {}
  return (text.split("\n").find((l) => l.trim()) || r.error?.message || `exit ${r.code}`).trim().slice(0, 300);
}

const PS_TIMEOUT_MS = 8_000;

// Never copy command output into the widget or log. Even stderr can contain
// private session content. Keep machine codes and known transport symptoms.
export function pollError(r, elapsedMs, answer) {
  const code = answer?.error?.code;
  const safeCode = typeof code === "string" && /^[a-z][a-z0-9_]{0,63}$/i.test(code) ? code : null;
  const signal = r.error?.signal;
  const reason = r.error?.code === "ERR_CHILD_PROCESS_STDIO_MAXBUFFER" ? "output too large"
    : r.timedOut ? "timeout"
    : signal ? "terminated by signal"
    : typeof r.error?.code === "string" ? "launch failed"
    : answer?.ok === false || answer?.error ? "Orca error"
    : !r.ok ? "command failed"
    : answer === undefined ? "answer is not JSON"
    : !Array.isArray(answer?.result?.worktrees) ? "no worktrees in the answer"
    : "invalid worktree data";
  const details = {
    reason, elapsedMs: Math.round(elapsedMs), timeoutMs: PS_TIMEOUT_MS,
    exit: r.exit ?? (typeof r.error?.code === "number" ? r.error.code : r.ok ? 0 : null),
    signal: signal ?? null, systemCode: typeof r.error?.code === "string" ? r.error.code : null,
    orcaCode: safeCode, stdoutBytes: r.timedOut ? null : Buffer.byteLength(r.stdout), stderrBytes: r.timedOut ? null : Buffer.byteLength(r.stderr),
    transport: (r.stderr + " " + (answer?.error?.message ?? "")).match(/\b(?:ECONNREFUSED|ECONNRESET|EPIPE|ETIMEDOUT|ENOENT|EACCES)\b/)?.[0] ?? null,
  };
  return Object.assign(new Error("orca worktree ps: " + reason), { details });
}

async function readOrca(orca) {
  const start = performance.now();
  let r;
  try {
    r = await run(orca, ["worktree", "ps", "--json", "--limit", "5000"], PS_TIMEOUT_MS);
  } catch (error) {
    r = { ok: false, stdout: "", stderr: "", error };
  }
  let answer;
  try { answer = JSON.parse(r.stdout); } catch {}
  const wts = answer?.result?.worktrees;
  if (!r.ok || answer?.ok === false || answer?.error || !Array.isArray(wts) ||
      wts.some(w => !w || typeof (w.identity?.key || w.worktreeId) !== "string" ||
        [w.path, w.branch, w.displayName, w.repo].some(x => x != null && typeof x !== "string") ||
        (w.childWorktreeIds != null && !Array.isArray(w.childWorktreeIds)) ||
        (w.agents != null && (!Array.isArray(w.agents) || w.agents.some(a => !a || typeof a !== "object"))))) {
    throw pollError(r, performance.now() - start, answer);
  }
  return wts;
}

function snapshotWidget(p, state, now) {
  const doc = buildWidget(state.last, state, readConfig(p.config).hide, now);
  if (state.lastGoodAt) doc.asOf = iso(state.lastGoodAt);
  if (state.failures >= 2) {
    doc.staleAfter = 1; // Use FreeDesk's native age indicator, anchored to the last successful poll.
    doc.panel.header = doc.tile.value + " · reconnecting";
    doc.panel.note = "Orca is unavailable. Showing the last list while retrying. " + doc.panel.note;
  }
  return doc;
}

let missingToolReported = false;

// Caller holds the state lock. Read again after the command so a concurrent
// Clear is reflected even when Orca is unavailable.
function missedPoll(p, error, now) {
  const state = loadState(p);
  const failures = (state.failures ?? 0) + 1;
  if (!state.lastGoodAt && state.snapshotVersion === SNAPSHOT_VERSION) {
    let saved;
    try { saved = readJson(p.widget, null); } catch { /* Never log a malformed widget's contents. */ }
    if (saved?.panel?.groups?.[0]?.items && Number.isFinite(Date.parse(saved.asOf))) {
      state.lastGoodAt = Date.parse(saved.asOf);
    }
  }
  const missing = error.details.reason === "tool missing";
  if (missing && !state.lastGoodAt) {
    if (!missingToolReported) log("Waiting for the Orca tool to be installed");
    missingToolReported = true;
  } else {
    const signature = JSON.stringify([error.details.reason, error.details.exit, error.details.signal,
      error.details.systemCode, error.details.orcaCode, error.details.transport]);
    if (failures <= 2 || state.failureSignature !== signature || now - (state.failureLoggedAt ?? 0) >= 300_000) {
      log("poll failed " + JSON.stringify({ ...error.details, failures, lastGoodAt: state.lastGoodAt ? iso(state.lastGoodAt) : null }));
      state.failureLoggedAt = now;
      state.failureSignature = signature;
    }
    state.failures = failures;
    writeJsonAtomic(p.state, state);
  }
  const doc = state.lastGoodAt ? snapshotWidget(p, state, now)
    : missing ? noOrcaWidget(now) : orcaErrorWidget(error.message, now);
  publish(p, doc, true);
  return doc;
}

function loadState(p) {
  return migrate(readJson(p.state, emptyState()));
}

let lastWrite = { file: null, content: null, at: 0 };

function publish(p, doc, force = false) {
  const content = contentOf(doc);
  const t = performance.now();
  if (!force && p.widget === lastWrite.file && content === lastWrite.content && t - lastWrite.at < REWRITE_AFTER_MS) {
    // A Clear in another process may have replaced the widget since our last write.
    try { if (contentOf(readJson(p.widget, null)) === content) return false; } catch {}
  }
  writeJsonAtomic(p.widget, doc);
  lastWrite = { file: p.widget, content, at: t };
  return true;
}

/// Serialize polls so their results are applied in order. The state lock is
/// released while Orca runs so Clear can finish even during a slow poll.
export async function poll(p = paths(), { force = true, findOrca = orcaPath } = {}) {
  return withLock(`${p.lock}.poll`, async () => {
    const orca = findOrca();
    if (!orca) {
      return withLock(p.lock, () => {
        return missedPoll(p, { details: { reason: "tool missing" } }, Date.now());
      });
    }
    missingToolReported = false;
    const first = await pollOnce(p, orca, force);
    if (!first.overlap) return first.doc;
    // Confirm a working observation with a read that began after Clear.
    // Bound the retry so repeated Clears cannot monopolize the poll lock.
    return (await pollOnce(p, orca, force)).doc;
  });
}

async function pollOnce(p, orca, force) {
  const seq = await withLock(p.lock, () => {
    const state = loadState(p);
    state.seq = (state.seq || 0) + 1;
    writeJsonAtomic(p.state, state);
    return state.seq;
  });
  let worktrees;
  try {
    worktrees = await readOrca(orca);
  } catch (e) {
    if (!e.details) throw e;
    await withLock(p.lock, () => missedPoll(p, e, Date.now()));
    throw e;
  }
  return withLock(p.lock, () => {
    const now = Date.now();
    const previous = loadState(p);
    let state, doc;
    try {
      state = advance(previous, worktrees, seq, now);
      state.lastGoodAt = now;
      doc = snapshotWidget(p, state, now);
    } catch (cause) {
      if (!(cause instanceof TypeError || cause instanceof RangeError)) throw cause;
      const error = Object.assign(new Error("orca worktree ps: invalid worktree data"), {
        details: { reason: "invalid worktree data", errorType: cause.name },
      });
      missedPoll(p, error, now);
      throw error;
    }
    writeJsonAtomic(p.state, state);
    publish(p, doc, force || !!previous.failures);
    if (previous.failures) log("poll recovered " + JSON.stringify({ failures: previous.failures, lastGoodAt: iso(now) }));
    const overlap = state.last.some((w) => w.status === "working" && state.sessions[keyOf(w)]?.clear?.seq > seq);
    return { doc, overlap };
  });
}

function sessionRow(worktrees, key) {
  return (worktrees || []).find((w) => isMain(w) && keyOf(w) === key);
}

async function runOrcaAction(runCommand, orca, args, failure, timeout = 10_000) {
  const r = await runCommand(orca, args, timeout);
  let reply;
  try { reply = JSON.parse(r.stdout); } catch {}
  if (!r.ok || reply?.ok === false) throw new Error(`${failure}: ${failureLine(r)}`);
  return reply?.result;
}

async function focusBotHome(row, orca, runCommand) {
  if (!selectorOf(row)) throw new Error("Orca did not provide an address for this Bot workspace");
  if (!row.bot) throw new Error("Orca did not identify the Bot for this workspace");
  const botArgs = ["--bot", row.bot, ...environmentArgs(row), "--json"];
  const listing = await runOrcaAction(runCommand, orca, ["bot", "chats", ...botArgs],
    "Orca did not list the Bot's chats", 5_000);
  const homes = Array.isArray(listing?.chats) ? listing.chats.filter((chat) =>
    chat.home === true && (chat.homeOf ?? "owner") === "owner" && typeof chat.id === "string" && chat.id) : [];
  if (homes.length !== 1) throw new Error("Orca did not identify a single owner home chat for this Bot");
  const result = await runOrcaAction(runCommand, orca, ["bot", "chats", "open", homes[0].id, "--focus", ...botArgs],
    "Orca did not open it");
  if (result?.focused !== true) throw new Error("Orca did not focus the Bot's home chat");
}

export async function clear(key, version, p = paths(), { findOrca = orcaPath } = {}) {
  // 0. Orca's tool first: without it nothing is recorded.
  const orca = requireOrca(findOrca);
  const snapshot = loadState(p);
  if (snapshot.last?.length && snapshot.snapshotVersion !== SNAPSHOT_VERSION) {
    await poll(p, { findOrca: () => orca });
  }
  // 1. Record the clear and rewrite the widget from the last reading.
  const recorded = await withLock(p.lock, () => {
    const previous = loadState(p);
    const row = sessionRow(previous.last, key);
    if (!row) throw new Error("this session is no longer in Orca's list");
    const args = ["worktree", "set", ...workspaceArgs(row), "--read", "--json"];
    const now = Date.now();
    const { state, clear } = recordClear(previous, key, version, now);
    const doc = snapshotWidget(p, state, now);
    writeJsonAtomic(p.state, state);
    try {
      publish(p, doc, true);
    } catch (e) {
      writeJsonAtomic(p.state, { ...previous, seq: state.seq });
      throw e;
    }
    return { args, clear, previousClear: previous.sessions[key].clear };
  });
  // 2. Mark it read in Orca; undo the clear on every failure (Orca refuses,
  //    or the run itself throws).
  try {
    await runOrcaAction(run, orca, recorded.args, "Orca did not mark it read");
  } catch (e) {
    await withLock(p.lock, () => {
      const current = loadState(p);
      const state = undoClear(current, key, recorded.clear, recorded.previousClear);
      if (state === current) return;
      writeJsonAtomic(p.state, state);
      const now = Date.now();
      publish(p, snapshotWidget(p, state, now), true);
    });
    throw e;
  }
  log(`cleared ${key} at observation ${recorded.clear.seq}`);
}

export async function open(key, p = paths(), { findOrca = orcaPath, runCommand = run } = {}) {
  const orca = requireOrca(findOrca);
  const state = loadState(p);
  let row = sessionRow(state.last, key);
  // Older snapshots discarded lineage and Bot metadata. Recheck the row first.
  if (row && state.snapshotVersion !== SNAPSHOT_VERSION) row = sessionRow(await readOrca(orca), key);
  if (!row) throw new Error("this session is no longer in Orca's list");
  if (row.botHome) {
    await focusBotHome(row, orca, runCommand);
  } else {
    const args = ["worktree", "activate", ...workspaceArgs(row), "--json"];
    const result = await runOrcaAction(runCommand, orca, args, "Orca did not open it");
    if (result?.hostWindow === "none") throw new Error("No Orca window is open on the workspace host");
    if (result?.hostWindow !== "requested") throw new Error("Orca could not reach the workspace host window");
  }
  if (!row.address?.environment || row.address.environment === "local") {
    const result = await runCommand("/usr/bin/open", ["-b", ORCA_BUNDLE_ID], 5_000);
    if (!result.ok) throw new Error(`Could not bring Orca to the foreground: ${failureLine(result)}`);
  }
}

async function watch(p = paths()) {
  log("watching");
  for (;;) {
    const started = performance.now();
    try { await poll(p, { force: false }); } catch (e) { if (!e.details) log(e.message); }
    const waitMs = readConfig(p.config).pollSeconds * 1000 - (performance.now() - started);
    await new Promise((r) => setTimeout(r, Math.max(1000, waitMs)));
  }
}

async function main(argv) {
  const [cmd = "emit", id, version] = argv;
  try {
    if (cmd === "watch") await watch();
    else if (cmd === "emit") { const doc = await poll(); log(`wrote ${doc.tile.value}`); }
    else if (cmd === "clear" && id && version !== undefined) await clear(id, version);
    else if (cmd === "open" && id) await open(id);
    else {
      console.error("usage: freedesk-agents-emit.mjs watch | emit | clear <itemId> <version> | open <itemId>");
      process.exit(2);
    }
  } catch (e) {
    console.error(e.message);
    process.exit(1);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  await main(process.argv.slice(2));
}
