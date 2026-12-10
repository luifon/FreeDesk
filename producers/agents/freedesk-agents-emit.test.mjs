// Tests for freedesk-agents-emit.mjs. Run: node --test producers/agents/*.test.mjs
// Synthetic Orca readings only. The integration tests run poll/clear against a
// fake `orca` program in a temporary folder (ORCA_BIN).
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  advance, buildWidget, isCleared, isHidden, isMain, waitingState, recordClear, undoClear, migrate, emptyState,
  keyOf, selectorOf, versionOf, changedAtOf, MAX_ROWS, poll, clear, orcaPath, paths, isExecutable,
} from "./freedesk-agents-emit.mjs";

const T0 = Date.parse("2026-12-04T10:00:00Z");
const MIN = 60_000;

function wt(over = {}) {
  return {
    worktreeId: "repo-a::/work/alpha",
    worktreeInstanceId: "inst-1",
    identity: { key: "wt2:local:inst-1" },
    repo: "alpha", path: "/work/alpha", branch: "refs/heads/main", displayName: "main",
    parentWorktreeId: null, childWorktreeIds: [], isArchived: false, isActive: false,
    unread: false, status: "active", lastActivityAt: T0 - 60 * MIN, agents: [],
    ...over,
  };
}
const agent = (state, at, prompt = "p1", over = {}) => ({ state, stateStartedAt: at, prompt, agentType: "claude", paneKey: "pane-1", ...over });
const KEY = "wt2:local:inst-1";

/// A small driver: polls take the next number, as poll() does.
class Sim {
  constructor(state = emptyState()) { this.state = state; this.now = T0; this.hide = []; }
  poll(wts, { now } = {}) {
    if (now !== undefined) this.now = now; else this.now += 10_000;
    const seq = this.state.seq + 1;
    this.state = advance({ ...this.state, seq }, wts, seq, this.now);
    this.doc = buildWidget(wts, this.state, this.hide, this.now);
    return this.doc;
  }
  /// A poll that took its number before a clear but read Orca after it.
  takeNumber() { const seq = this.state.seq + 1; this.state = { ...this.state, seq }; return seq; }
  finishPoll(seq, wts) { this.now += 10_000; this.state = advance(this.state, wts, seq, this.now); this.doc = buildWidget(wts, this.state, this.hide, this.now); return this.doc; }
  clear(key = KEY, version = versionOf(this.state.sessions[key]), wall = this.now + 1000) {
    const r = recordClear(this.state, key, version, wall);
    this.state = r.state;
    return r.clear;
  }
  items() { return this.doc.panel.groups[0].items; }
  titles() { return this.items().map((i) => i.title); }
}

const waiting = (over = {}) => wt({ unread: true, status: "done", agents: [agent("done", T0 - 10 * MIN)], ...over });
const working = (over = {}) => wt({ status: "working", agents: [agent("working", T0, "p2")], ...over });

test("only main sessions are listed; workers and archived worktrees never", () => {
  const sim = new Sim();
  const worker = wt({ worktreeId: "repo-a::/work/w1", identity: { key: "wt2:local:w1" }, displayName: "w1", parentWorktreeId: "repo-a::/work/alpha", unread: true });
  const archived = wt({ worktreeId: "repo-a::/old", identity: { key: "wt2:local:old" }, isArchived: true, unread: true });
  assert.equal(isMain(worker), false);
  sim.poll([waiting(), worker, archived]);
  assert.deepEqual(sim.titles(), ["main"]);
});

test("waiting states; a working session is never listed", () => {
  assert.equal(waitingState(wt({ status: "permission" }), {}), "needs approval");
  assert.equal(waitingState(wt({ unread: true }), {}), "unread");
  assert.equal(waitingState(wt({ agents: [agent("idle", T0, "p", { interrupted: true })] }), {}), "interrupted");
  assert.equal(waitingState(wt({ status: "working", unread: true }), {}), null);
  assert.equal(waitingState(wt(), { finished: true }), "finished");
  assert.equal(waitingState(wt(), {}), null);
});

test("rows: name first, project in the meta line, every waiting session counted, identity as item id", () => {
  const sim = new Sim();
  const many = Array.from({ length: 9 }, (_, i) => wt({ worktreeId: `r::/w/${i}`, identity: { key: `k${i}` }, displayName: `s${i}`, unread: true }));
  sim.poll(many);
  assert.equal(sim.items().length, 9);
  assert.equal(sim.doc.tile.value, "9 waiting");
  assert.equal(sim.doc.panel.header, "9 waiting · main sessions only");
  assert.match(sim.items()[0].meta, /^alpha · /);
  assert.ok(sim.items().every((i) => /^k\d$/.test(i.id)));
  assert.deepEqual(sim.items()[0].open, { action: "agents.open" });
  assert.deepEqual(sim.items()[0].actions, [{ id: "agents.clear", label: "Clear", dismiss: true }]);
});

test("tile level: red with an approval, amber otherwise, none at 0", () => {
  assert.equal(new Sim().poll([wt({ status: "permission" })]).tile.level, "bad");
  assert.equal(new Sim().poll([waiting()]).tile.level, "warn");
  const clear = new Sim().poll([wt()]);
  assert.equal(clear.tile.level, undefined);
  assert.equal(clear.tile.value, "0 waiting");
});

test("hide list: a name for any project, or project/name", () => {
  const w = wt({ displayName: "overnight", repo: "game" });
  assert.equal(isHidden(w, ["overnight"]), true);
  assert.equal(isHidden(w, ["game/overnight"]), true);
  assert.equal(isHidden(w, ["other/overnight"]), false);
  const sim = new Sim(); sim.hide = ["Overnight"];
  sim.poll([waiting({ displayName: "overnight", repo: "game" })]);
  assert.equal(sim.items().length, 0);
  assert.match(sim.doc.panel.note, /Hidden by your list: overnight\./);
});

test("cleared: Orca refreshes that change prompt, pane, times or unread never bring it back", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  sim.clear();
  const refreshes = [
    waiting({ unread: false }),
    waiting({ agents: [agent("done", T0 + 5 * MIN, "another prompt", { paneKey: "pane-9" })] }),          // new pane, prompt and time
    waiting({ agents: [agent("done", T0 + 6 * MIN, ""), agent("done", T0 + 7 * MIN, "x", { paneKey: "p2" })] }), // empty prompt, second old pane
    waiting({ unread: true, lastActivityAt: T0 + 9 * MIN }),                                                 // unread set again
    wt({ status: "permission", agents: [agent("waiting", T0 + 9 * MIN, "y")] }),                            // approval state without work
    wt({ agents: [agent("idle", T0, "p", { interrupted: true })] }),                                         // interrupted flag
  ];
  for (const r of refreshes) sim.poll([r]);
  assert.equal(sim.items().length, 0);
  assert.equal(isCleared(sim.state.sessions[KEY]), true);
  assert.equal(sim.doc.tile.value, "0 waiting");
});

test("cleared: an Orca restart (the poll fails, then a restored snapshot with new times) does not bring it back", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  sim.clear();
  // During the restart no reading arrives (poll() throws and writes nothing).
  // The restored snapshot: all agents re-created with new state times and prompts.
  sim.poll([wt({ unread: true, status: "done", agents: [agent("done", T0 + 30 * MIN, "restored prompt", { paneKey: "new-pane" })] })]);
  sim.poll([wt({ unread: true, status: "active", agents: [agent("done", T0 + 31 * MIN, "", { paneKey: "new-pane" })] })]);
  assert.equal(sim.items().length, 0);
});

test("a cleared session returns after the producer saw it working at a later poll and then stopped", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  sim.clear();
  sim.poll([working()]);
  assert.equal(sim.items().length, 0);              // working: not listed
  sim.poll([waiting({ agents: [agent("done", T0, "p2")] })]);
  assert.deepEqual(sim.titles(), ["main"]);
  const s = sim.state.sessions[KEY];
  assert.ok(s.stopWorkingSeq > s.clear.seq);
  // FreeDesk's dismissal is older than the row's changedAt.
  assert.ok(Date.parse(sim.items()[0].changedAt) > s.clear.wall);
});

test("a turn repeating the same prompt returns when a poll saw it working", () => {
  const sim = new Sim();
  sim.poll([waiting({ agents: [agent("done", T0, "same")] })]);
  sim.clear();
  sim.poll([wt({ status: "working", agents: [agent("working", T0, "same")] })]);
  sim.poll([waiting({ agents: [agent("done", T0, "same")] })]);
  assert.deepEqual(sim.titles(), ["main"]);
});

test("a turn that starts and ends between two polls is not seen (documented limit)", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  sim.clear();
  sim.poll([waiting({ agents: [agent("done", T0 + 20 * MIN, "new turn")] })]);
  assert.equal(sim.items().length, 0);
});

test("working seen only before the clear, stop seen after it: stays cleared (no misdated stop)", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  sim.poll([working()]);                        // working at poll 2
  sim.clear();                                  // the user clears the old row (still version of the first stop)
  sim.poll([waiting({ agents: [agent("done", T0, "p2")] })]);   // stop seen after the clear
  assert.equal(sim.items().length, 0);
  sim.poll([working()]);
  sim.poll([waiting()]);
  assert.deepEqual(sim.titles(), ["main"]);
});

test("a poll that took its number before the clear does not count as work after it", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  const early = sim.takeNumber();               // poll starts
  sim.clear();                                  // clear gets a later number
  sim.finishPoll(early, [working()]);           // that poll read "working" after the clear
  sim.poll([waiting()]);                        // stop
  assert.equal(sim.items().length, 0);
});

test("clear refuses when the session stopped again after the row was shown", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  const seen = versionOf(sim.state.sessions[KEY]);
  sim.poll([working()]);
  sim.poll([waiting()]);                        // a newer stop
  assert.throws(() => sim.clear(KEY, seen), /stopped again/);
  assert.deepEqual(sim.titles(), ["main"]);
});

test("clear of a session that left Orca's list is refused", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  assert.throws(() => sim.clear("wt2:local:other", "1"), /no longer/);
});

test("undo: when Orca refuses to mark read, the clear is removed and the row shows again", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  const c = sim.clear();
  sim.state = undoClear(sim.state, KEY, c);
  sim.poll([waiting()]);
  assert.deepEqual(sim.titles(), ["main"]);
  // An undo for an older clear does not remove a newer one.
  const c2 = sim.clear();
  sim.state = undoClear(sim.state, KEY, { ...c2, seq: c2.seq - 1 });
  assert.equal(isCleared(sim.state.sessions[KEY]), true);
});

test("a worktree created again at the same path is a new session: no inherited clear, and the old clear cannot reach it", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  sim.clear();
  const again = waiting({ worktreeInstanceId: "inst-2", identity: { key: "wt2:local:inst-2" } });
  sim.poll([again]);
  assert.deepEqual(sim.titles(), ["main"]);
  assert.equal(sim.items()[0].id, "wt2:local:inst-2");
  assert.equal(selectorOf(again), "identity:wt2:local:inst-2");
  // Without an identity key: worktree id plus instance id.
  assert.equal(keyOf(wt({ identity: null, worktreeInstanceId: "i9" })), "repo-a::/work/alpha|i9");
});

test("clock steps do not change the order; changedAt stays later than the dismissal", () => {
  const sim = new Sim();
  sim.poll([waiting()], { now: T0 });
  sim.clear(KEY, undefined, T0 + 60 * MIN);       // clock at the clear: one hour later
  sim.poll([waiting()], { now: T0 - 120 * MIN });   // clock stepped back two hours
  assert.equal(sim.items().length, 0);
  sim.poll([working()], { now: T0 - 119 * MIN });
  sim.poll([waiting()], { now: T0 - 118 * MIN });
  assert.deepEqual(sim.titles(), ["main"]);
  const s = sim.state.sessions[KEY];
  assert.equal(changedAtOf(s, T0), s.clear.wall + 1000);
  assert.ok(Date.parse(sim.items()[0].changedAt) > T0 + 60 * MIN);
});

test("finished: seen working then stopped while not shown in Orca; cleared by looking at it", () => {
  const sim = new Sim();
  sim.poll([working()]);
  sim.poll([wt({ agents: [agent("done", T0)] })]);
  assert.equal(sim.items()[0].badge.text, "finished");
  sim.poll([wt({ isActive: true, agents: [agent("done", T0)] })]);
  assert.equal(sim.items().length, 0);
});

test("approval rows first, then the latest observed stop", () => {
  const sim = new Sim();
  const a = (o) => wt({ worktreeId: "r::a", identity: { key: "a" }, displayName: "a", ...o });
  const b = (o) => wt({ worktreeId: "r::b", identity: { key: "b" }, displayName: "b", ...o });
  const c = wt({ worktreeId: "r::c", identity: { key: "c" }, displayName: "c", status: "permission" });
  sim.poll([a({ unread: true }), b({ status: "working" }), c]);
  sim.poll([a({ unread: true }), b({ unread: true }), c]);
  assert.deepEqual(sim.titles(), ["c", "b", "a"]);
});

test("version 1 state: its clears are kept until the session works again", () => {
  const v1 = { sessions: { "repo-a::/work/alpha": { stoppedAt: T0 - MIN, clearedAt: T0, working: false } } };
  const sim = new Sim(migrate(v1));
  sim.poll([waiting()]);
  assert.equal(sim.items().length, 0);
  sim.poll([working()]);
  sim.poll([waiting()]);
  assert.deepEqual(sim.titles(), ["main"]);
});

test("over 500 rows: the first 500 are listed and the note says so", () => {
  const sim = new Sim();
  sim.poll(Array.from({ length: MAX_ROWS + 3 }, (_, i) => wt({ worktreeId: `r::${i}`, identity: { key: `k${i}` }, unread: true })));
  assert.equal(sim.items().length, MAX_ROWS);
  assert.equal(sim.doc.tile.value, `${MAX_ROWS + 3} waiting`);
  assert.match(sim.doc.panel.note, /^The first 500 of 503 are listed\./);
});

// ---------- integration: poll and clear against a fake orca ----------

function fakeOrca(dir) {
  const bin = path.join(dir, "orca");
  fs.writeFileSync(bin, `#!/bin/sh
case "$2" in
  ps) cat "${dir}/ps.json" ;;
  set) echo "$@" >> "${dir}/set.log"; [ -f "${dir}/refuse" ] && { echo "orca: refused" >&2; exit 1; }; echo '{"ok":true}' ;;
  activate) echo "$@" >> "${dir}/activate.log"; echo '{"ok":true}' ;;
esac
`);
  fs.chmodSync(bin, 0o755);
  return bin;
}
function setup() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fd-agents-it-"));
  process.env.ORCA_BIN = fakeOrca(dir);
  const p = {
    widget: path.join(dir, "agents.widget.json"), state: path.join(dir, "agents-state.json"),
    config: path.join(dir, "agents-config.json"), lock: path.join(dir, "agents.lock"),
  };
  const setOrca = (wts) => fs.writeFileSync(path.join(dir, "ps.json"), JSON.stringify({ result: { worktrees: wts } }));
  const doc = () => JSON.parse(fs.readFileSync(p.widget, "utf8"));
  const items = () => doc().panel.groups[0].items;
  return { dir, p, setOrca, doc, items, done: () => fs.rmSync(dir, { recursive: true, force: true }) };
}

test("integration: clear writes the clear and the widget before Orca is asked, then three polls keep it away", async () => {
  const t = setup();
  try {
    t.setOrca([waiting()]);
    await poll(t.p);
    const version = t.items()[0].version;
    await clear(KEY, version, t.p);
    assert.equal(t.items().length, 0);
    assert.equal(t.doc().tile.value, "0 waiting");            // count updated with the clear, not at the next poll
    assert.match(fs.readFileSync(path.join(t.dir, "set.log"), "utf8"), /--worktree identity:wt2:local:inst-1 --read/);
    t.setOrca([waiting({ unread: true, agents: [agent("done", T0 + 99 * MIN, "restored")] })]);
    for (let i = 0; i < 3; i++) await poll(t.p);
    assert.equal(t.items().length, 0);
    t.setOrca([working()]); await poll(t.p);
    t.setOrca([waiting()]); await poll(t.p);
    assert.equal(t.items().length, 1);
  } finally { t.done(); }
});

test("integration: Orca refuses the mark-read: clear fails and the row is listed again", async () => {
  const t = setup();
  try {
    t.setOrca([waiting()]);
    await poll(t.p);
    fs.writeFileSync(path.join(t.dir, "refuse"), "");
    await assert.rejects(clear(KEY, t.items()[0].version, t.p), /Orca did not mark it read: orca: refused/);
    assert.equal(t.items().length, 1);
    assert.equal(isCleared(JSON.parse(fs.readFileSync(t.p.state, "utf8")).sessions[KEY]), false);
  } finally { t.done(); }
});

test("integration: polls and a clear running at the same time keep every number unique and the clear", async () => {
  const t = setup();
  try {
    t.setOrca([waiting()]);
    await poll(t.p);
    const version = t.items()[0].version;
    await Promise.all([poll(t.p), clear(KEY, version, t.p), poll(t.p), poll(t.p)]);
    const st = JSON.parse(fs.readFileSync(t.p.state, "utf8"));
    assert.equal(st.seq, 5);                                    // 4 polls + 1 clear, no number taken twice
    assert.equal(isCleared(st.sessions[KEY]), true);
    assert.equal(t.items().length, 0);
  } finally { t.done(); }
});

test("Orca's tool is found in ORCA_BIN, Orca.app or PATH; null when Orca is not installed", () => {
  const have = (set) => (p) => set.has(p);
  assert.equal(orcaPath({ ORCA_BIN: "/x/orca" }, "/home/u", have(new Set(["/x/orca"]))), "/x/orca");
  assert.equal(orcaPath({}, "/home/u", have(new Set(["/home/u/Applications/Orca.app/Contents/Resources/bin/orca"]))),
    "/home/u/Applications/Orca.app/Contents/Resources/bin/orca");
  assert.equal(orcaPath({ PATH: "/opt/tools:relative" }, "/home/u", have(new Set(["/opt/tools/orca"]))), "/opt/tools/orca");
  assert.equal(orcaPath({ PATH: "/usr/bin" }, "/home/u", have(new Set())), null);
});

test("integration: without Orca the widget says it needs Orca and how to set it up; the state is not touched", async () => {
  const t = setup();
  try {
    const doc = await poll(t.p, { findOrca: () => null });
    assert.deepEqual(doc.tile, { kind: "text", label: "Agents", value: "needs Orca", level: "warn" });
    assert.match(t.doc().panel.empty, /Orca is not installed/);
    assert.match(t.doc().panel.note, /orca\.dev/);
    assert.equal(fs.existsSync(t.p.state), false);
  } finally { t.done(); }
});

test("paths follow FREEDESK_SUPPORT_DIR when it is absolute", () => {
  assert.equal(paths("/home/u", {}).widget, "/home/u/Library/Application Support/FreeDesk/widgets/agents.widget.json");
  assert.equal(paths("/home/u", { FREEDESK_SUPPORT_DIR: "/tmp/fd" }).config, "/tmp/fd/agents-config.json");
  assert.equal(paths("/home/u", { FREEDESK_SUPPORT_DIR: "rel" }).fd, "/home/u/Library/Application Support/FreeDesk");
});

test("an Orca tool that exists but cannot be run is not used", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fd-agents-exec-"));
  const notExec = path.join(dir, "orca");
  fs.writeFileSync(notExec, "#!/bin/sh\n");
  fs.chmodSync(notExec, 0o644);
  // Only the temporary file is a candidate (this Mac may have a real Orca).
  const onlyThis = (p) => p === notExec && isExecutable(p);
  assert.equal(isExecutable(notExec), false);
  assert.equal(orcaPath({ ORCA_BIN: notExec, PATH: "" }, "/nonexistent-home", onlyThis), null);
  fs.chmodSync(notExec, 0o755);
  assert.equal(orcaPath({ ORCA_BIN: notExec, PATH: "" }, "/nonexistent-home", onlyThis), notExec);
  assert.equal(isExecutable(dir), false);   // a folder is not a program
});

test("integration: Orca output this producer cannot read shows an error in the widget, not the install prompt", async () => {
  const t = setup();
  try {
    fs.writeFileSync(path.join(t.dir, "ps.json"), "this is not JSON");
    await assert.rejects(poll(t.p), /orca worktree ps/);
    assert.equal(t.doc().tile.value, "Orca error");
    assert.equal(t.doc().tile.level, "bad");
    assert.match(t.doc().panel.empty, /orca worktree ps/);
    fs.writeFileSync(path.join(t.dir, "ps.json"), JSON.stringify({ result: { other: [] } }));
    await assert.rejects(poll(t.p), /no worktrees/);
    assert.match(t.doc().panel.empty, /no worktrees/);
    t.setOrca([waiting()]);
    await poll(t.p);
    assert.equal(t.items().length, 1);
  } finally { t.done(); }
});

test("integration: Clear without Orca fails before anything is recorded", async () => {
  const t = setup();
  try {
    t.setOrca([waiting()]);
    await poll(t.p);
    const version = t.items()[0].version;
    const before = fs.readFileSync(t.p.state, "utf8");
    await assert.rejects(clear(KEY, version, t.p, { findOrca: () => null }), /Orca is not installed/);
    assert.equal(fs.readFileSync(t.p.state, "utf8"), before);
    assert.equal(t.items().length, 1);
  } finally { t.done(); }
});
