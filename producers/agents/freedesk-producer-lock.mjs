// freedesk-producer-lock: the lock that the FreeDesk producers written in
// JavaScript use, so one run at a time reads and writes their files.
//
// The lock is a folder (mkdir is atomic) with an "owner" file that holds the
// owner's process id. A waiting process takes the lock over only when that
// process no longer exists. The decision does not use file times, so a change
// of the system clock cannot make a live lock look old. When the owner file
// is missing (the owner died between mkdir and writing it), the folder is
// taken over after `orphanPolls` checks that all found it missing.
import fs from "node:fs";
import path from "node:path";

export function pidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === "EPERM"; }
}

function ownerPid(dir) {
  try { return Number.parseInt(fs.readFileSync(path.join(dir, "owner"), "utf8"), 10); } catch { return null; }
}

function removeLock(dir) {
  try { fs.rmSync(path.join(dir, "owner"), { force: true }); fs.rmdirSync(dir); } catch {}
}

/// Runs `fn` while holding the lock folder `dir`. Throws when the lock is
/// still held by a live process after `waitMs`.
export async function withLock(dir, fn, { waitMs = 8_000, stepMs = 100, orphanPolls = 20, alive = pidAlive } = {}) {
  fs.mkdirSync(path.dirname(dir), { recursive: true });
  const tries = Math.max(1, Math.ceil(waitMs / stepMs));
  let missingOwner = 0;
  for (let i = 0; ; i++) {
    try {
      fs.mkdirSync(dir);
      fs.writeFileSync(path.join(dir, "owner"), String(process.pid));
      break;
    } catch (e) {
      if (e.code !== "EEXIST") throw e;
      const pid = ownerPid(dir);
      if (pid === null) {
        if (++missingOwner >= orphanPolls) { removeLock(dir); missingOwner = 0; continue; }
      } else {
        missingOwner = 0;
        if (!alive(pid)) { removeLock(dir); continue; }
      }
      if (i >= tries) throw new Error("another producer run holds the lock");
      await new Promise((r) => setTimeout(r, stepMs));
    }
  }
  try { return await fn(); } finally {
    if (ownerPid(dir) === process.pid) removeLock(dir);
  }
}
