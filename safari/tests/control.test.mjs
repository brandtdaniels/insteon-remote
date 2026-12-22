// node --test safari/tests/
import test from "node:test";
import assert from "node:assert/strict";
import { controlCheck } from "../web/control.js";

const device = "1A.2B.3C", tokens = { routes: "R", control: "C" };

/// A stand-in service with the documented scopes. `faults` changes one behaviour.
function service({ state = "off", faults = {} } = {}) {
  const s = { state, sent: [], seen: new Map() };
  const answer = (status, body, replayed = false) => ({ status, replayed, body: JSON.stringify(body) });
  const forbidden = answer(403, { code: "forbidden", sent: false });
  s.send = async ({ method, path, token, key, body }) => {
    if (!token) return answer(401, { code: "authenticationRequired", sent: false });
    if (path === "/api/v1/devices") return answer(200, { devices: [{ address: device }] });
    if (path.startsWith("/api/v1/routes/")) return token === "R" ? answer(200, {}) : forbidden;
    assert.equal(method, "POST");
    if (token !== "C" && !faults.routesMayCommand) return forbidden;
    const { action } = JSON.parse(body);
    if (action === "status") return answer(200, { outcome: "read", status: { value: s.state === "on" ? 255 : 0 } });
    if (key && s.seen.has(key)) return { ...s.seen.get(key), replayed: !faults.noReplay };
    s.sent.push(action);
    if (!faults.deviceIgnores) s.state = action;
    if (faults.loseAnswer && s.sent.length === 1) throw new Error("no answer in 30 s");
    const done = answer(200, { outcome: "acknowledged" });
    if (key) s.seen.set(key, done);
    return done;
  };
  return s;
}

async function run(s) {
  const lines = []; let n = 0;
  const result = await controlCheck({ send: s.send, tokens, device, newKey: () => `k${++n}`, report: (name, ok) => lines.push([name, ok]) });
  return { ...result, failed: lines.filter(([, ok]) => !ok).map(([name]) => name) };
}

for (const state of ["on", "off"]) {
  test(`a plug that starts ${state} is switched once and put back once`, async () => {
    const s = service({ state });
    assert.deepEqual(await run(s), { passed: true, restored: true, failed: [] });
    assert.deepEqual(s.sent, state === "on" ? ["off", "on"] : ["on", "off"]);
    assert.equal(s.state, state);
  });
}

test("a routes token that may command fails the check, and the plug is never switched", async () => {
  const s = service({ faults: { routesMayCommand: true } });
  const result = await run(s);
  assert.deepEqual(result.failed, ["Routes token can't send a command"]);
  assert.equal(s.state, "off");
  assert.deepEqual(s.sent, ["off"]);
});

test("a lost answer isn't sent again: the plug is read, then put back", async () => {
  const s = service({ faults: { loseAnswer: true } });
  const result = await run(s);
  assert.equal(result.passed, false);
  assert.equal(result.restored, true);
  assert.deepEqual(s.sent, ["on", "off"]);
});

test("a plug that doesn't change fails the check and isn't sent a needless command", async () => {
  const s = service({ faults: { deviceIgnores: true } });
  const result = await run(s);
  assert.deepEqual(result.failed, ["Plug reads on"]);
  assert.deepEqual(s.sent, ["on"]);
});

test("a repeat the service doesn't mark as replayed fails the check", async () => {
  assert.deepEqual((await run(service({ faults: { noReplay: true } }))).failed, ["Same request again is replayed, not resent"]);
});
