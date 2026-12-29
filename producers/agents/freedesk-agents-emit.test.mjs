// Tests for freedesk-agents-emit.mjs. Run: node --test producers/agents/*.test.mjs
// Synthetic Orca readings only. The integration tests run poll/clear against a
// fake `orca` program in a temporary folder (ORCA_BIN).
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import {
  advance, buildWidget, isCleared, isHidden, isMain, waitingState, recordClear, undoClear, migrate, emptyState,
  keyOf, selectorOf, versionOf, changedAtOf, MAX_ROWS, poll, clear, open, orcaPath, paths, isExecutable, run, pollError,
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

test("undo: a failed second Clear preserves the first Clear's changedAt floor", () => {
  const sim = new Sim();
  sim.poll([waiting()]);
  const first = sim.clear();
  sim.poll([working()], { now: first.wall - 5000 });
  sim.poll([waiting()], { now: first.wall - 2000 });
  const changedAt = sim.items()[0].changedAt;
  const second = sim.clear();
  sim.state = undoClear(sim.state, KEY, second, first);
  sim.poll([waiting()], { now: first.wall - 1000 });
  assert.equal(sim.items()[0].changedAt, changedAt);
  assert.equal(sim.state.sessions[KEY].clear, first);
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
hold() {
  [ -f "${dir}/hold-$1" ] || return 0
  touch "${dir}/started-$1"
  while [ ! -f "${dir}/release-$1" ]; do sleep 0.02; done
}
case "$2" in
  ps)
    hold poll
    cat "${dir}/ps.json"
    if [ -f "${dir}/next-ps.json" ]; then mv "${dir}/next-ps.json" "${dir}/ps.json"; fi ;;
  set)
    echo "$@" >> "${dir}/set.log"
    case "$4" in *inst-1) hold first-clear ;; esac
    if [ -f "${dir}/refuse" ]; then echo "orca: refused" >&2; exit 1; fi
    case "$4" in
      *inst-1) if [ -f "${dir}/refuse-first" ]; then
        echo '{"ok":false,"error":{"message":"first row refused"}}'
        exit 0
      fi ;;
    esac
    echo '{"ok":true}' ;;
  chats)
    if [ "$3" != open ]; then
      printf '%s\\n' "$@" >> "${dir}/chats.log"
      cat "${dir}/chats.json"
      exit
    fi
    printf '%s\\n' "$@" >> "${dir}/open.log"
    if [ -f "${dir}/refuse-open" ]; then echo "orca: refused open" >&2; exit 1; fi
    if [ -f "${dir}/focus.json" ]; then cat "${dir}/focus.json"; else echo '{"ok":true,"result":{"focused":true}}'; fi ;;
  activate)
    printf '%s\\n' "$@" >> "${dir}/open.log"
    if [ -f "${dir}/activate.json" ]; then cat "${dir}/activate.json"; else echo '{"ok":true,"result":{"hostWindow":"requested"}}'; fi ;;
esac
`);
  fs.chmodSync(bin, 0o755);
  return bin;
}
function setup() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fd-agents-it-"));
  const previous = process.env.ORCA_BIN;
  const bin = fakeOrca(dir);
  process.env.ORCA_BIN = bin;
  const p = paths(dir, { FREEDESK_SUPPORT_DIR: dir });
  const setResult = (file, result) => fs.writeFileSync(path.join(dir, file), JSON.stringify({ ok: true, result }));
  const setOrca = (worktrees, file = "ps.json") => setResult(file, { worktrees });
  const doc = () => JSON.parse(fs.readFileSync(p.widget, "utf8"));
  const state = () => JSON.parse(fs.readFileSync(p.state, "utf8"));
  const items = () => doc().panel.groups[0].items;
  const touch = (file) => fs.writeFileSync(path.join(dir, file), "");
  const command = (...args) => promisify(execFile)(process.execPath, [
    fileURLToPath(new URL("./freedesk-agents-emit.mjs", import.meta.url)), ...args,
  ], { env: { ...process.env, ORCA_BIN: bin, FREEDESK_SUPPORT_DIR: dir }, timeout: 5_000 });
  async function waitFor(file) {
    for (let attempt = 0; attempt < 200; attempt++) {
      if (fs.existsSync(path.join(dir, file))) return;
      await delay(10);
    }
    assert.fail(`fake Orca did not write ${file}`);
  }
  function done() {
    if (previous === undefined) delete process.env.ORCA_BIN;
    else process.env.ORCA_BIN = previous;
    fs.rmSync(dir, { recursive: true, force: true });
  }
  return { dir, p, setOrca, setResult, doc, state, items, touch, command, waitFor, done };
}

const botHome = (over = {}) => waiting({
  worktreeId: "folder:bot-home", identity: null, worktreeInstanceId: null, displayName: "Research & Writing",
  workspaceKind: "folder-workspace", bot: "Research & Writing", botHome: true,
  address: { worktree: "folder:bot-home", environment: "paired-mac" },
  agents: [
    agent("done", T0, "transient prompt", { orcaSessionId: "other-chat", paneKey: "other-pane" }),
    agent("done", T0, "home prompt", { orcaSessionId: "exact-chat", paneKey: "home-pane" }),
  ],
  ...over,
});

const ownerHome = { id: "exact-chat", home: true, homeOf: "owner" };
const folderWorker = (over = {}) => waiting({
  worktreeId: "repo-a::/work/folder-worker", identity: { key: "wt2:local:folder-worker" },
  parentWorktreeId: null, workspaceLineage: { parentWorkspaceKey: "folder:bot-home" },
  parent: { state: "known", selector: "folder:bot-home" },
  ...over,
});
const paneWorker = (over = {}) => waiting({
  worktreeId: "repo-a::/work/pane-worker", identity: { key: "wt2:local:pane-worker" },
  agents: [agent("done", T0, "worker prompt", { parentPaneKey: "home-pane" })],
  ...over,
});

test("integration: Bot Open resolves the owner's home with two or zero reported agents", async () => {
  const t = setup();
  const foregrounded = [];
  const options = {
    runCommand: async (program, args, timeout) => {
      if (program !== "/usr/bin/open") return run(program, args, timeout);
      foregrounded.push(args);
      return { ok: true };
    },
  };
  try {
    const bot = botHome();
    const worker = folderWorker();
    const byPane = paneWorker();
    // Orca also annotates ordinary worktrees with the Bot that created them.
    const ordinary = waiting({ bot: bot.bot });
    t.setResult("chats.json", { chats: [
      { id: "other-chat", home: false, title: "Home Chat" },
      { id: "guest-home", home: true, homeOf: "guest" },
      ownerHome,
    ] });
    t.setOrca([bot, ordinary, worker, byPane]);
    await poll(t.p);
    assert.equal(t.items().length, 2);
    assert.match(t.items().find((i) => i.id === keyOf(bot)).meta, / · 2 workers · /);
    await open(keyOf(bot), t.p, options);
    await open(KEY, t.p, options);
    await assert.rejects(open(keyOf(worker), t.p, options), /no longer/);
    await assert.rejects(open(keyOf(byPane), t.p, options), /no longer/);
    await assert.rejects(clear(keyOf(worker), "1", t.p), /no longer/);
    await assert.rejects(clear(keyOf(byPane), "1", t.p), /no longer/);
    await clear(KEY, versionOf(t.state().sessions[KEY]), t.p);
    assert.deepEqual(t.items().map((i) => i.id), [keyOf(bot)]);
    assert.match(t.items()[0].meta, / · 2 workers · /);
    t.setOrca([botHome({ agents: [] }), ordinary, worker, byPane]);
    await poll(t.p);
    await open(keyOf(bot), t.p, options);
    const openHome = ["bot", "chats", "open", "exact-chat", "--focus", "--bot", bot.bot, "--environment", "paired-mac", "--json"];
    assert.deepEqual(fs.readFileSync(path.join(t.dir, "open.log"), "utf8").trim().split("\n"), [
      ...openHome,
      "worktree", "activate", "--worktree", "identity:wt2:local:inst-1", "--json",
      ...openHome,
    ]);
    assert.equal(foregrounded.length, 1);
    assert.match(fs.readFileSync(path.join(t.dir, "chats.log"), "utf8"), /--bot\nResearch & Writing\n--environment\npaired-mac/);
    assert.doesNotMatch(fs.readFileSync(t.p.state, "utf8"), /transient prompt|home prompt|worker prompt/);
    await clear(keyOf(bot), versionOf(t.state().sessions[keyOf(bot)]), t.p);
    assert.match(fs.readFileSync(path.join(t.dir, "set.log"), "utf8"), /--worktree folder:bot-home --environment paired-mac --read/);
    assert.deepEqual(t.items(), []);
  } finally { t.done(); }
});

test("integration: upgrade resolves legacy Bot rows and refuses an unavailable or ambiguous route", async () => {
  const t = setup();
  let foregrounded = false;
  const options = {
    runCommand: async (program, args, timeout) => {
      if (program !== "/usr/bin/open") return run(program, args, timeout);
      foregrounded = true;
      return { ok: true };
    },
  };
  try {
    const bot = botHome();
    const key = keyOf(bot);
    t.setResult("chats.json", { chats: [ownerHome] });
    t.setOrca([bot]);
    await poll(t.p);
    const old = t.state();
    delete old.snapshotVersion;
    delete old.last[0].botHome;
    delete old.last[0].address;
    fs.writeFileSync(t.p.state, JSON.stringify(old));
    t.touch("refuse-open");
    await assert.rejects(open(key, t.p, options), /Orca did not open it: orca: refused open/);
    const log = path.join(t.dir, "open.log");
    assert.match(fs.readFileSync(log, "utf8"), /chats\nopen\nexact-chat/);
    fs.unlinkSync(log);
    t.setResult("chats.json", { chats: [ownerHome, { ...ownerHome, id: "second-owner-home" }] });
    t.setOrca([bot]);
    await poll(t.p);
    await assert.rejects(open(key, t.p, options), /single owner home chat/);
    t.setResult("chats.json", { chats: [{ id: "other-chat", home: false }] });
    await assert.rejects(open(key, t.p, options), /single owner home chat/);
    t.setOrca([botHome({ address: null })]);
    await poll(t.p);
    await assert.rejects(open(key, t.p, options), /provide an address/);
    await assert.rejects(clear(key, t.items()[0].version, t.p), /provide an address/);
    assert.equal(fs.existsSync(log), false);
    assert.equal(fs.existsSync(path.join(t.dir, "set.log")), false);
    assert.equal(foregrounded, false);
  } finally { t.done(); }
});

test("integration: main agents in mixed rows retain their own status and worker rows stay excluded", async () => {
  const t = setup();
  try {
    const workerAgent = agent("working", T0, "worker prompt", {
      agentType: "worker-engine", parentPaneKey: "home-pane", interrupted: true,
    });
    const bot = botHome({ agents: [agent("working", T0, "", { paneKey: "home-pane" })], status: "working" });
    const linked = folderWorker({ status: "working" });
    const detached = paneWorker({ status: "working" });
    const mainAgent = agent("working", T0, "", { agentType: "main-engine" });
    t.setOrca([bot, linked, detached, wt({ status: "working", agents: [mainAgent, workerAgent] })]);
    await poll(t.p);
    const mixed = wt({ status: "working", agents: [{ ...mainAgent, state: "done" }, workerAgent] });
    t.setOrca([botHome(), folderWorker(), paneWorker(), mixed]);
    await poll(t.p);
    const widget = t.items();
    assert.equal(widget.length, 2);
    assert.equal(widget.find((i) => i.id === KEY).badge.text, "finished");
    assert.match(widget.find((i) => i.id === KEY).meta, /main-engine/);
    assert.equal(t.state().sessions[keyOf(linked)], undefined);
    assert.equal(t.state().sessions[keyOf(detached)], undefined);
    await clear(keyOf(bot), versionOf(t.state().sessions[keyOf(bot)]), t.p);
    assert.deepEqual(t.items().map((i) => i.id), [KEY]);
    const permission = { ...mixed, agents: [mainAgent, { ...mainAgent, state: "blocked" }, workerAgent] };
    assert.equal(waitingState(permission, {}), "needs approval");
    assert.equal(waitingState({ ...mixed, status: "permission" }, {}), null);
  } finally { t.done(); }
});

test("integration: old snapshots are refreshed before Clear can act on a folder or pane worker", async () => {
  const t = setup();
  try {
    const linked = folderWorker();
    const detached = paneWorker();
    // The preceding producer stored rows without folder lineage and could list pane workers.
    const oldLinked = { ...linked, workspaceLineage: undefined, parent: undefined };
    const oldDetached = { ...detached, agents: [agent("done", T0)] };
    t.setOrca([oldLinked, oldDetached]);
    await poll(t.p);
    const old = t.state();
    delete old.snapshotVersion;
    fs.writeFileSync(t.p.state, JSON.stringify(old));
    t.setOrca([linked, detached]);
    for (const w of [linked, detached]) {
      await assert.rejects(open(keyOf(w), t.p, { runCommand: () => assert.fail("opened a worker") }), /no longer/);
      await assert.rejects(clear(keyOf(w), "1", t.p), /no longer/);
    }
    assert.equal(t.items().length, 0);
    assert.equal(fs.existsSync(path.join(t.dir, "set.log")), false);
  } finally { t.done(); }
});

test("integration: Open rejects missing window and refused focus acknowledgments", async () => {
  const t = setup();
  const options = {
    runCommand: (program, args, timeout) => {
      assert.notEqual(program, "/usr/bin/open", "should only foreground after confirmed navigation");
      return run(program, args, timeout);
    },
  };
  try {
    const bot = botHome({ address: { worktree: "folder:bot-home", environment: "local" } });
    t.setOrca([bot, waiting()]);
    t.setResult("chats.json", { chats: [ownerHome] });
    await poll(t.p);
    t.setResult("activate.json", { hostWindow: "none" });
    await assert.rejects(open(KEY, t.p, options), /No Orca window/);
    t.setResult("activate.json", { hostWindow: "unavailable" });
    await assert.rejects(open(KEY, t.p, options), /could not reach/);
    t.setResult("activate.json", { navigated: true });
    await assert.rejects(open(KEY, t.p, options), /could not reach/);
    t.setResult("focus.json", { focused: false });
    await assert.rejects(open(keyOf(bot), t.p, options), /did not focus/);
    t.setResult("focus.json", {});
    await assert.rejects(open(keyOf(bot), t.p, options), /did not focus/);
  } finally { t.done(); }
});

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

test("integration: rapid Clears finish during a blocked poll and a refusal restores only its own row", async () => {
  const t = setup();
  let polling;
  let first;
  const other = waiting({ worktreeId: "repo-b::/work/other", identity: { key: "wt2:local:inst-2" } });
  const worker = wt({ worktreeId: "repo-a::/work/worker", parentWorktreeId: wt().worktreeId });
  try {
    t.setOrca([working({ childWorktreeIds: [worker.worktreeId] }), other, worker]);
    await poll(t.p, { force: false });
    t.setOrca([wt({ childWorktreeIds: [worker.worktreeId] }), other, worker]);
    await poll(t.p, { force: false });
    const version = versionOf(t.state().sessions[KEY]);
    const otherVersion = versionOf(t.state().sessions[keyOf(other)]);
    t.touch("hold-poll");
    t.touch("hold-first-clear");
    t.touch("refuse-first");
    polling = poll(t.p, { force: false });
    await t.waitFor("started-poll");
    first = assert.rejects(t.command("clear", KEY, version), /first row refused/);
    await t.waitFor("started-first-clear");
    assert.deepEqual(t.items().map((i) => i.id), [keyOf(other)]);
    await t.command("clear", keyOf(other), otherVersion);
    assert.equal(t.items().length, 0);
    t.touch("release-first-clear");
    await first;
    assert.equal(t.items()[0].badge.text, "finished");
    assert.match(t.items()[0].meta, / · 1 worker · /);
    t.touch("release-poll");
    await polling;
    const state = t.state();
    assert.equal(state.seq, 5);
    assert.equal(state.sessions[KEY].clear, null);
    assert.equal(state.sessions[keyOf(other)].clear.seq, 5);
    assert.deepEqual(t.items().map((i) => i.id), [KEY]);
    assert.equal(fs.existsSync(t.p.lock), false);
    assert.equal(fs.existsSync(`${t.p.lock}.poll`), false);
  } finally {
    t.touch("release-first-clear");
    t.touch("release-poll");
    await Promise.allSettled([polling, first]);
    t.done();
  }
});

for (const confirms of [false, true]) {
  test(`integration: an overlapping working observation ${confirms ? "is confirmed by" : "cannot substitute for"} a post-Clear poll`, async () => {
    const t = setup();
    let polling;
    try {
      t.setOrca([waiting()]);
      await poll(t.p);
      const version = t.items()[0].version;
      t.setOrca([working()]);
      t.setOrca([confirms ? working() : waiting()], "next-ps.json");
      t.touch("hold-poll");
      polling = poll(t.p);
      await t.waitFor("started-poll");
      await t.command("clear", KEY, version);
      t.touch("release-poll");
      await polling;
      assert.equal(t.state().seq, 4, "poll immediately took one new reading after Clear");
      t.setOrca([waiting()]);
      await poll(t.p);
      assert.equal(t.state().sessions[KEY].stopWorkingSeq, confirms ? 4 : 2);
      assert.equal(t.state().sessions[KEY].clear.seq, 3);
      assert.equal(t.items().length, confirms ? 1 : 0);
      await assert.rejects(t.command("clear", KEY, version), /stopped again/);
    } finally {
      t.touch("release-poll");
      await Promise.allSettled([polling]);
      t.done();
    }
  });
}

test("integration: a failing widget write leaves Clear unapplied and frees the lock", async () => {
  const t = setup();
  try {
    t.setOrca([waiting()]);
    await poll(t.p);
    const version = t.items()[0].version;
    fs.unlinkSync(t.p.widget);
    fs.mkdirSync(t.p.widget);
    await assert.rejects(clear(KEY, version, t.p), /rename/);
    assert.equal(t.state().sessions[KEY].clear, null);
    assert.equal(fs.existsSync(`${t.p.widget}.${process.pid}.tmp`), false);
    assert.equal(fs.existsSync(t.p.lock), false);
    assert.equal(fs.existsSync(path.join(t.dir, "set.log")), false);
    fs.rmdirSync(t.p.widget);
    await poll(t.p);
    await clear(KEY, version, t.p);
    assert.equal(t.items().length, 0);
  } finally { t.done(); }
});


test("integration: a missed poll keeps the snapshot, a second marks it stale until recovery", async () => {
  const t = setup();
  try {
    t.setOrca([waiting()]);
    const good = await poll(t.p, { force: false });
    const legacy = t.state();
    delete legacy.lastGoodAt;
    fs.writeFileSync(t.p.state, JSON.stringify(legacy));
    fs.writeFileSync(path.join(t.dir, "ps.json"), "bad JSON");
    await assert.rejects(t.command("emit"), /answer is not JSON/);
    assert.deepEqual(t.doc(), good);
    await assert.rejects(poll(t.p), /answer is not JSON/);
    assert.equal(t.doc().asOf, good.asOf);
    assert.equal(t.doc().staleAfter, 1);
    assert.match(t.doc().panel.header, /reconnecting/);
    assert.deepEqual(t.items(), good.panel.groups[0].items);
    const version = t.items()[0].version;
    t.touch("refuse");
    await assert.rejects(clear(KEY, version, t.p), /refused/);
    assert.equal(t.items().length, 1);
    assert.equal(t.doc().asOf, good.asOf);
    fs.unlinkSync(path.join(t.dir, "refuse"));
    await clear(KEY, version, t.p);
    await poll(t.p, { findOrca: () => null });
    assert.equal(t.items().length, 0);
    assert.equal(t.doc().asOf, good.asOf);
    t.setOrca([waiting()]);
    await poll(t.p, { force: false });
    assert.equal(t.items().length, 0);
    assert.equal(t.doc().staleAfter, good.staleAfter);
    assert.doesNotMatch(t.doc().panel.header, /reconnecting/);
    assert.ok(Date.parse(t.doc().asOf) > Date.parse(good.asOf));
  } finally { t.done(); }
});

test("integration: preserve even an empty list across malformed responses and error envelopes", async () => {
  const t = setup();
  try {
    t.setOrca([]);
    const good = await poll(t.p);
    t.setOrca([null]);
    await assert.rejects(poll(t.p), /invalid worktree/);
    assert.deepEqual(t.doc(), good);
    fs.writeFileSync(path.join(t.dir, "ps.json"), JSON.stringify({
      ok: false, error: { code: "runtime_unavailable", message: "private text" }, result: { worktrees: [] }
    }));
    await assert.rejects(t.command("emit"), e => {
      assert.match(e.stdout, /runtime_unavailable/);
      assert.doesNotMatch(e.stdout + e.stderr, /private text/);
      return true;
    });
    assert.equal(t.doc().asOf, good.asOf);
    assert.equal(t.doc().staleAfter, 1);
    t.setOrca([waiting()]);
    await poll(t.p, { force: false });
    assert.equal(t.items().length, 1);
  } finally { t.done(); }
});

test("poll diagnostics distinguish timeout, signal, exit and launch failure without command output", async () => {
  const timed = await run("/bin/sleep", ["5"], 50);
  const timeout = pollError(timed, 51).details;
  assert.equal(timeout.reason, "timeout");
  assert.equal(timeout.signal, "SIGTERM");
  assert.equal(timeout.elapsedMs, 51);
  const inherited = await run("/bin/sh", ["-c", "sleep 2 & exit 0"], 400);
  assert.equal(inherited.timedOut, true);
  assert.equal(inherited.exit, 0);
  assert.equal(inherited.error.signal, null);
  const refused = await run("/bin/sh", ["-c", "echo private ECONNREFUSED >&2; exit 9"], 5000);
  const details = pollError(refused, 100).details;
  assert.equal(details.exit, 9);
  assert.equal(details.transport, "ECONNREFUSED");
  assert.doesNotMatch(JSON.stringify(details), /private/);
  const signal = await run("/bin/sh", ["-c", "kill -TERM $$"], 5000);
  assert.equal(pollError(signal, 1).details.reason, "terminated by signal");
  const missing = await run("/not/a/command", [], 5000);
  assert.equal(pollError(missing, 1).details.systemCode, "ENOENT");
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

test("an Orca tool that exists but cannot be run is not used", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fd-agents-exec-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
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
    assert.match(t.doc().panel.note, /orca worktree ps/);
    fs.writeFileSync(path.join(t.dir, "ps.json"), JSON.stringify({ result: { other: [] } }));
    await assert.rejects(poll(t.p), /no worktrees/);
    assert.match(t.doc().panel.note, /no worktrees/);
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

test("integration: log repeated failures sparingly and report a changed cause immediately", async t => {
  const f = setup();
  try {
    const lines = [];
    t.mock.method(console, "log", line => lines.push(line));
    for (let i = 0; i < 3; i++) await poll(f.p, { findOrca: () => null });
    assert.equal(lines.length, 1);
    f.setOrca([waiting()]);
    await poll(f.p);
    lines.length = 0;
    f.setOrca([null]);
    for (let i = 0; i < 4; i++) await assert.rejects(poll(f.p), /invalid worktree/);
    assert.equal(lines.length, 2);
    assert.equal(f.state().failures, 4);
    fs.writeFileSync(path.join(f.dir, "ps.json"), "private body");
    await assert.rejects(poll(f.p), /answer is not JSON/);
    assert.equal(lines.length, 3);
    assert.doesNotMatch(lines.join(" "), /private body/);
    f.setOrca([waiting()]);
    await poll(f.p);
    assert.match(lines.at(-1), /poll recovered.*"failures":5/);
    assert.equal(f.state().failures, undefined);
  } finally { f.done(); }
});
