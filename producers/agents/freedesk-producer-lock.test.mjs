// Tests for freedesk-producer-lock.mjs. Run: node --test producers/agents/*.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { withLock } from "./freedesk-producer-lock.mjs";

function tmp() { return fs.mkdtempSync(path.join(os.tmpdir(), "fd-lock-test-")); }

test("runs one holder at a time", async () => {
  const dir = tmp();
  try {
    const lock = path.join(dir, "x.lock");
    const order = [];
    await Promise.all([
      withLock(lock, async () => { order.push("1+"); await new Promise((r) => setTimeout(r, 200)); order.push("1-"); }),
      new Promise((r) => setTimeout(r, 20)).then(() => withLock(lock, async () => { order.push("2+"); order.push("2-"); })),
    ]);
    assert.deepEqual(order, ["1+", "1-", "2+", "2-"]);
    assert.equal(fs.existsSync(lock), false);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test("takes over a lock whose owner process is gone, whatever the folder's time", async () => {
  const dir = tmp();
  try {
    const lock = path.join(dir, "x.lock");
    fs.mkdirSync(lock);
    fs.writeFileSync(path.join(lock, "owner"), "999999");
    const future = new Date(Date.now() + 3600_000);
    fs.utimesSync(lock, future, future);            // a clock step does not matter
    assert.equal(await withLock(lock, async () => "ran", { alive: () => false }), "ran");
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test("waits for a live owner even when the folder looks old, then gives up", async () => {
  const dir = tmp();
  try {
    const lock = path.join(dir, "x.lock");
    fs.mkdirSync(lock);
    fs.writeFileSync(path.join(lock, "owner"), String(process.pid));
    const past = new Date(Date.now() - 24 * 3600_000);
    fs.utimesSync(lock, past, past);
    await assert.rejects(withLock(lock, async () => "ran", { waitMs: 300, stepMs: 50 }), /holds the lock/);
    assert.equal(fs.existsSync(lock), true);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test("takes over a folder without an owner file after several checks", async () => {
  const dir = tmp();
  try {
    const lock = path.join(dir, "x.lock");
    fs.mkdirSync(lock);
    assert.equal(await withLock(lock, async () => "ran", { stepMs: 10, orphanPolls: 3 }), "ran");
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});
