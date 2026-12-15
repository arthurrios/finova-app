/**
 * Relay rules with in-memory fakes: no Firebase, no network. Run: npm test (in functions/).
 */

"use strict";

const test = require("node:test");
const assert = require("node:assert");
const {makeRelay, WINDOW_MS, sha256, joinSecretFor, tokenHash} = require("../relay");

/** @return {object} an in-memory store with the shape relay.js expects */
function memoryStore() {
  const groups = new Map();
  const groupDevices = new Map();
  const accountLimits = new Map();
  const accountDevices = new Map();
  const devs = (map, id) => {
    if (!map.has(id)) map.set(id, new Map());
    return map.get(id);
  };
  return {
    groups, groupDevices, accountDevices,
    getGroup: async (id) => (groups.has(id) ? {...groups.get(id)} : null),
    putGroup: async (id, data) => groups.set(id, {...data}),
    deleteGroup: async (id) => {
      groups.delete(id); groupDevices.delete(id);
    },
    groupsOfUid: async (uid) =>
      [...groups.entries()].filter(([, g]) => (g.members || []).includes(uid)).map(([id]) => id),
    listGroupDevices: async (id) => [...devs(groupDevices, id).entries()].map(([hash, d]) => ({hash, ...d})),
    putGroupDevice: async (id, hash, d) => devs(groupDevices, id).set(hash, d),
    deleteGroupDevice: async (id, hash) => devs(groupDevices, id).delete(hash),
    deleteGroupDevicesOfUid: async (id, uid) => {
      for (const [hash, d] of devs(groupDevices, id)) if (d.uid === uid) devs(groupDevices, id).delete(hash);
    },
    listAccountDevices: async (uid) => [...devs(accountDevices, uid).entries()].map(([hash, d]) => ({hash, ...d})),
    putAccountDevice: async (uid, hash, d) => devs(accountDevices, uid).set(hash, d),
    deleteAccountDevice: async (uid, hash) => devs(accountDevices, uid).delete(hash),
    deleteAccount: async (uid) => {
      accountDevices.delete(uid); accountLimits.delete(uid);
    },
    updateLimit: async (kind, id, decide) => {
      const holder = kind === "group" ? groups : accountLimits;
      const data = holder.get(id) || {};
      const state = {lastSent: data.lastSent || 0, pending: !!data.pending, pendingSkip: data.pendingSkip || "",
        taskQueued: !!data.taskQueued};
      const decision = decide(state);
      holder.set(id, {...data, ...decision.state});
      return decision;
    },
  };
}

/** @return {object} relay + fakes */
function setup() {
  const store = memoryStore();
  const sent = [];
  const queued = [];
  let clock = 1800000000000;
  const dead = new Set();
  const relay = makeRelay({
    store,
    send: async (tokens, data) => {
      sent.push({tokens: [...tokens].sort(), data});
      return tokens.filter((t) => dead.has(t));
    },
    enqueue: async (payload, delay) => queued.push({payload, delay}),
    now: () => clock,
  });
  return {relay, store, sent, queued, dead, advance: (ms) => {
    clock += ms;
  }};
}

const KEY = Buffer.alloc(32, 7);
const SECRET = joinSecretFor(KEY);
const HASH = sha256(SECRET);
const tok = (name) => `token-${name}-${"x".repeat(30)}`;

/**
 * Owner A makes g1; B joins; A, A2 (A's 2nd phone) and B register.
 * @param {object} t the setup
 */
async function groupWithMembers(t) {
  await t.relay.createRelayGroup("A", {groupId: "g1", joinHash: HASH});
  await t.relay.joinRelayGroup("B", {groupId: "g1", joinSecret: SECRET});
  await t.relay.registerGroupDevice("A", {groupId: "g1", token: tok("a1"), platform: "ios"});
  await t.relay.registerGroupDevice("A", {groupId: "g1", token: tok("a2"), platform: "ios"});
  await t.relay.registerGroupDevice("B", {groupId: "g1", token: tok("b1"), platform: "android"});
}

test("join secret matches the iOS derivation (HMAC-SHA256(key, wake-join))", () => {
  // Same key and value as GroupDriveTests.testJoinSecretMatchesTheRelay on iOS.
  assert.strictEqual(SECRET, "5a99f17641e4c696d6f1ea626afefddf93ec352ffb2fd574f741980ae939f634");
});

test("a signed-out call is refused", async () => {
  const t = setup();
  await assert.rejects(t.relay.createRelayGroup(undefined, {groupId: "g1", joinHash: HASH}), {code: "unauthenticated"});
});

test("a wrong join secret is refused", async () => {
  const t = setup();
  await t.relay.createRelayGroup("A", {groupId: "g1", joinHash: HASH});
  const wrong = {groupId: "g1", joinSecret: "0".repeat(64)};
  await assert.rejects(t.relay.joinRelayGroup("M", wrong), {code: "permission-denied"});
  assert.deepStrictEqual((await t.store.getGroup("g1")).members, ["A"]);
});

test("not a member: register and changed are refused", async () => {
  const t = setup();
  await groupWithMembers(t);
  await assert.rejects(t.relay.registerGroupDevice("M", {groupId: "g1", token: tok("m")}), {code: "permission-denied"});
  await assert.rejects(t.relay.groupChanged("M", {groupId: "g1"}), {code: "permission-denied"});
  assert.strictEqual(t.sent.length, 0);
});

test("another login can not take over a group id", async () => {
  const t = setup();
  await t.relay.createRelayGroup("A", {groupId: "g1", joinHash: HASH});
  await assert.rejects(t.relay.createRelayGroup("M", {groupId: "g1", joinHash: HASH}), {code: "already-exists"});
});

test("a change wakes every other device, not the sender, with data only", async () => {
  const t = setup();
  await groupWithMembers(t);
  await t.relay.groupChanged("A", {groupId: "g1", token: tok("a1")});
  assert.deepStrictEqual(t.sent, [{tokens: [tok("a2"), tok("b1")].sort(), data: {type: "group-wake", g: "g1"}}]);
});

test("two calls in one window give two wake-ups, the second at the window end", async () => {
  const t = setup();
  await groupWithMembers(t);
  await t.relay.groupChanged("A", {groupId: "g1", token: tok("a1")});
  t.advance(5000);
  const second = await t.relay.groupChanged("B", {groupId: "g1", token: tok("b1")});
  assert.deepStrictEqual(second, {sent: 0, queued: true});
  assert.strictEqual(t.sent.length, 1);
  assert.deepStrictEqual(t.queued, [{payload: {kind: "group", id: "g1"}, delay: 25}]);

  // A third call in the same window queues nothing more.
  t.advance(1000);
  await t.relay.groupChanged("B", {groupId: "g1", token: tok("b1")});
  assert.strictEqual(t.queued.length, 1);

  t.advance(24000);
  await t.relay.trailingSend(t.queued[0].payload);
  assert.strictEqual(t.sent.length, 2);
  assert.deepStrictEqual(t.sent[1].tokens, [tok("a1"), tok("a2")].sort(), "only B called in the window: B is skipped");

  // The task again with nothing pending sends nothing.
  await t.relay.trailingSend(t.queued[0].payload);
  assert.strictEqual(t.sent.length, 2);
});

test("two different callers in one window: the trailing wake skips nobody", async () => {
  const t = setup();
  await groupWithMembers(t);
  await t.relay.groupChanged("A", {groupId: "g1", token: tok("a1")});
  t.advance(1000);
  await t.relay.groupChanged("B", {groupId: "g1", token: tok("b1")});
  await t.relay.groupChanged("A", {groupId: "g1", token: tok("a2")});
  await t.relay.trailingSend({kind: "group", id: "g1"});
  assert.deepStrictEqual(t.sent[1].tokens, [tok("a1"), tok("a2"), tok("b1")].sort());
});

test("after the window a call sends at once again", async () => {
  const t = setup();
  await groupWithMembers(t);
  await t.relay.groupChanged("A", {groupId: "g1", token: tok("a1")});
  t.advance(WINDOW_MS);
  await t.relay.groupChanged("A", {groupId: "g1", token: tok("a1")});
  assert.strictEqual(t.sent.length, 2);
  assert.strictEqual(t.queued.length, 0);
});

test("dead tokens are removed", async () => {
  const t = setup();
  await groupWithMembers(t);
  t.dead.add(tok("b1"));
  await t.relay.groupChanged("A", {groupId: "g1", token: tok("a1")});
  const left = (await t.store.listGroupDevices("g1")).map((d) => d.hash).sort();
  assert.deepStrictEqual(left, [tokenHash(tok("a1")), tokenHash(tok("a2"))].sort());
});

test("leave removes the uid and its devices; an owner leaving moves ownership to the first joiner", async () => {
  const t = setup();
  await groupWithMembers(t);
  await t.relay.joinRelayGroup("C", {groupId: "g1", joinSecret: SECRET});
  await t.relay.leaveRelayGroup("A", {groupId: "g1"});
  const group = await t.store.getGroup("g1");
  assert.strictEqual(group.ownerUid, "B");
  assert.deepStrictEqual(group.members, ["B", "C"]);
  assert.deepStrictEqual((await t.store.listGroupDevices("g1")).map((d) => d.uid), ["B"]);
});

test("owner removes a member; only the owner may; rotate changes the join proof", async () => {
  const t = setup();
  await groupWithMembers(t);
  await assert.rejects(t.relay.removeRelayMember("B", {groupId: "g1", uid: "A"}), {code: "permission-denied"});
  await t.relay.removeRelayMember("A", {groupId: "g1", uid: "B"});
  assert.deepStrictEqual((await t.store.getGroup("g1")).members, ["A"]);
  await assert.rejects(t.relay.groupChanged("B", {groupId: "g1"}), {code: "permission-denied"});

  const newSecret = joinSecretFor(Buffer.alloc(32, 9));
  await t.relay.rotateJoinSecret("A", {groupId: "g1", joinHash: sha256(newSecret)});
  await assert.rejects(t.relay.joinRelayGroup("B", {groupId: "g1", joinSecret: SECRET}), {code: "permission-denied"});
  await t.relay.joinRelayGroup("D", {groupId: "g1", joinSecret: newSecret});
  assert.deepStrictEqual((await t.store.getGroup("g1")).members, ["A", "D"]);
});

test("owner's account delete deletes the group: members woken once, every entry gone", async () => {
  const t = setup();
  await groupWithMembers(t);
  await t.relay.createRelayGroup("A", {groupId: "solo", joinHash: HASH});
  await t.relay.registerAccountDevice("A", {token: tok("a1")});
  await t.relay.accountDeleted("A");
  assert.strictEqual(await t.store.getGroup("g1"), null, "never handed to a member (Arthur's rule 2026-12-11)");
  assert.deepStrictEqual(await t.store.listGroupDevices("g1"), []);
  assert.strictEqual(await t.store.getGroup("solo"), null);
  assert.deepStrictEqual(await t.store.listAccountDevices("A"), []);
  assert.deepStrictEqual(t.sent, [{tokens: [tok("b1")], data: {type: "group-wake", g: "g1"}}],
    "only the member's phone, so it pulls and finds the folder gone");
  assert.deepStrictEqual(await t.relay.trailingSend({kind: "group", id: "g1"}), {sent: 0});
  assert.strictEqual(t.store.groups.has("g1"), false, "the task does not bring the doc back");
});

test("member's account delete: the group stays with its owner; the member and its phones go", async () => {
  const t = setup();
  await groupWithMembers(t);
  await t.relay.accountDeleted("B");
  const group = await t.store.getGroup("g1");
  assert.strictEqual(group.ownerUid, "A");
  assert.deepStrictEqual(group.members, ["A"]);
  assert.deepStrictEqual((await t.store.listGroupDevices("g1")).map((d) => d.uid).sort(), ["A", "A"]);
  assert.deepStrictEqual(t.sent, []);
});

test("only the owner deletes the group", async () => {
  const t = setup();
  await groupWithMembers(t);
  await assert.rejects(t.relay.deleteRelayGroup("B", {groupId: "g1"}), {code: "permission-denied"});
  await t.relay.deleteRelayGroup("A", {groupId: "g1"});
  assert.strictEqual(await t.store.getGroup("g1"), null);
  assert.deepStrictEqual(t.sent, [{tokens: [tok("b1")], data: {type: "group-wake", g: "g1"}}], "members woken");
  assert.deepStrictEqual(await t.relay.trailingSend({kind: "group", id: "g1"}), {sent: 0});
  assert.strictEqual(t.store.groups.has("g1"), false, "the task does not bring the doc back");
});

test("one login on Drive: a change wakes this login's other phones only", async () => {
  const t = setup();
  await t.relay.registerAccountDevice("A", {token: tok("a1"), platform: "ios"});
  await t.relay.registerAccountDevice("A", {token: tok("a2"), platform: "android"});
  await t.relay.registerAccountDevice("B", {token: tok("b1"), platform: "ios"});
  await t.relay.accountChanged("A", {token: tok("a1")});
  assert.deepStrictEqual(t.sent, [{tokens: [tok("a2")], data: {type: "account-wake"}}]);
  t.advance(2000);
  await t.relay.accountChanged("A", {token: tok("a2")});
  assert.deepStrictEqual(t.queued, [{payload: {kind: "account", id: "A"}, delay: 28}]);
  await t.relay.trailingSend(t.queued[0].payload);
  assert.deepStrictEqual(t.sent[1].tokens, [tok("a1")]);
});

test("bad input is refused", async () => {
  const t = setup();
  await assert.rejects(t.relay.createRelayGroup("A", {groupId: "g/1", joinHash: HASH}), {code: "invalid-argument"});
  await assert.rejects(t.relay.createRelayGroup("A", {groupId: "g1", joinHash: "nope"}), {code: "invalid-argument"});
  await assert.rejects(t.relay.registerAccountDevice("A", {token: "short"}), {code: "invalid-argument"});
});
