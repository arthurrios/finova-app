/**
 * Group notice rules with in-memory fakes: no Firebase, no network. Run: npm test (in functions/).
 */

"use strict";

const test = require("node:test");
const assert = require("node:assert");
const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const {
  makeNotices, failureName, BOX_LENGTH, MAX_TOKENS, MAX_PER_WINDOW, WINDOW_MS, EXPIRY_SECONDS,
} = require("../notice");
const {sha256, joinSecretFor} = require("../relay");

/** @return {object} an in-memory store with the shape notice.js expects */
function memoryStore() {
  const docs = new Map();
  return {
    docs,
    get: async (id) => (docs.has(id) ? {...docs.get(id)} : null),
    create: async (id, data) => {
      if (docs.has(id)) return false;
      docs.set(id, {...data});
      return true;
    },
    update: async (id, fields) => docs.set(id, {...docs.get(id), ...fields}),
    remove: async (id) => docs.delete(id),
    countInWindow: async (id, decide) => {
      const d = decide({windowStart: docs.get(id).windowStart || 0, windowCount: docs.get(id).windowCount || 0});
      docs.set(id, {...docs.get(id), ...d.state});
      return d.allowed;
    },
  };
}

const groupKey = crypto.randomBytes(32);
const joinSecret = joinSecretFor(groupKey);
const ownerSecret = crypto.randomBytes(32).toString("hex");
const box = Buffer.alloc(1564, 7).toString("base64");
const tokenA = "token-of-phone-A-000000000000";
const tokenB = "token-of-phone-B-000000000000";

/** @return {object} notices + fakes, with one registered group "G1" */
async function setup() {
  const store = memoryStore();
  const sent = [];
  let clock = 1800000000000;
  const dead = new Set();
  const failing = new Map();
  const notices = makeNotices({
    store,
    now: () => clock,
    send: async (tokens, message) => {
      sent.push({tokens, message});
      return tokens.map((t) => (dead.has(t) ? "messaging/registration-token-not-registered" : failing.get(t) || null));
    },
  });
  await notices.registerNoticeGroup({groupId: "G1", joinHash: sha256(joinSecret), ownerHash: sha256(ownerSecret)});
  return {notices, store, sent, dead, failing, tick: (ms) => {
    clock += ms;
  }};
}

test("the box is one fixed size", () => {
  assert.strictEqual(BOX_LENGTH, box.length);
});

test("a member with the group secret sends a visible, short-lived alert with the box", async () => {
  const {notices, sent} = await setup();
  const result = await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA, tokenB]});
  assert.deepStrictEqual(result, {sent: 2, failed: {}, dead: []});
  assert.deepStrictEqual(sent[0].tokens, [tokenA, tokenB]);
  const apns = sent[0].message.apns;
  assert.strictEqual(apns.headers["apns-push-type"], "alert");
  assert.strictEqual(apns.headers["apns-priority"], "10");
  assert.strictEqual(Number(apns.headers["apns-expiration"]), 1800000000 + EXPIRY_SECONDS);
  assert.strictEqual(apns.payload.aps["mutable-content"], 1);
  assert.strictEqual(apns.payload.aps.alert["loc-key"], "groups.push.alert.body");
  assert.strictEqual(apns.payload.nb, box);
  assert.strictEqual(sent[0].message.android.ttl, EXPIRY_SECONDS * 1000);
});

test("a View only member's address goes to the owner as a quiet background push", async () => {
  const {notices, sent} = await setup();
  const result = await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA], kind: "address"});
  assert.deepStrictEqual(result, {sent: 1, failed: {}, dead: []});
  const apns = sent[0].message.apns;
  assert.strictEqual(apns.headers["apns-push-type"], "background");
  assert.strictEqual(apns.headers["apns-priority"], "5");
  assert.deepStrictEqual(apns.payload.aps, {"content-available": 1});
  assert.strictEqual(apns.payload.nb, box);
  assert.strictEqual(apns.payload.nk, "address");
  assert.strictEqual(sent[0].message.android.data.type, "group-address");
  assert.ok(!JSON.stringify(sent[0].message).includes("G1"));
});

test("an address push still needs the group secret, and only known kinds pass", async () => {
  const {notices, sent} = await setup();
  const wrong = "f".repeat(64);
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret: wrong, box, tokens: [tokenA], kind: "address"}),
    {code: "permission-denied"});
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA], kind: "silent"}),
    {code: "invalid-argument"});
  assert.strictEqual(sent.length, 0);
});

test("no plain group id, name or member data goes in the push", async () => {
  const {notices, sent} = await setup();
  await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA]});
  const text = JSON.stringify(sent[0].message);
  assert.ok(!text.includes("G1"), "the group id is only inside the box");
});

test("a wrong secret, an unknown group or a bad box sends nothing", async () => {
  const {notices, sent} = await setup();
  const wrong = joinSecretFor(crypto.randomBytes(32));
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret: wrong, box, tokens: [tokenA]}),
    {code: "permission-denied"});
  await assert.rejects(notices.groupNotice({groupId: "G9", joinSecret, box, tokens: [tokenA]}), {code: "not-found"});
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret, box: box.slice(1), tokens: [tokenA]}),
    {code: "invalid-argument"}, "a box of another length is refused, so lengths can not leak");
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret, box, tokens: []}), {code: "invalid-argument"});
  const many = Array.from({length: MAX_TOKENS + 1}, (_, i) => `token-number-${i}-000000000000`);
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret, box, tokens: many}), {code: "invalid-argument"});
  assert.strictEqual(sent.length, 0);
});

test("only the group's own data is stored: no tokens, no uid, no box", async () => {
  const {notices, store} = await setup();
  await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA, tokenB]});
  assert.deepStrictEqual(Object.keys(store.docs.get("G1")).sort(),
    ["joinHash", "ownerHash", "windowCount", "windowStart"]);
  const text = JSON.stringify([...store.docs.values()]);
  assert.ok(!text.includes(tokenA) && !text.includes(box) && !text.includes(joinSecret));
});

test("dead addresses come back as indexes into the list the phone sent", async () => {
  const {notices, dead} = await setup();
  dead.add(tokenB);
  const result = await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA, tokenB, tokenB]});
  assert.deepStrictEqual(result, {sent: 1, failed: {"messaging/registration-token-not-registered": 1}, dead: [1]});
});

test("a group sends at most a set number of notices per window", async () => {
  const {notices, tick} = await setup();
  for (let i = 0; i < MAX_PER_WINDOW; i++) {
    await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA]});
  }
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA]}),
    {code: "resource-exhausted"});
  tick(WINDOW_MS);
  await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA]});
});

test("another owner can not take a group; the owner can register again", async () => {
  const {notices} = await setup();
  const other = sha256(crypto.randomBytes(32).toString("hex"));
  await assert.rejects(notices.registerNoticeGroup({groupId: "G1", joinHash: sha256(joinSecret), ownerHash: other}),
    {code: "already-exists"});
  assert.deepStrictEqual(
    await notices.registerNoticeGroup({groupId: "G1", joinHash: sha256(joinSecret), ownerHash: sha256(ownerSecret)}),
    {ok: true});
});

test("after the owner rotates the key, the old secret stops working", async () => {
  const {notices, sent} = await setup();
  const newSecret = joinSecretFor(crypto.randomBytes(32));
  await assert.rejects(notices.rotateNoticeKey({groupId: "G1", ownerSecret: sha256("x"), joinHash: sha256(newSecret)}),
    {code: "permission-denied"}, "a member who is not the owner can not rotate");
  await notices.rotateNoticeKey({groupId: "G1", ownerSecret, joinHash: sha256(newSecret)});
  await assert.rejects(notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA]}),
    {code: "permission-denied"});
  await notices.groupNotice({groupId: "G1", joinSecret: newSecret, box, tokens: [tokenA]});
  assert.strictEqual(sent.length, 1);
});

test("only the owner deletes the group", async () => {
  const {notices, store} = await setup();
  await assert.rejects(notices.deleteNoticeGroup({groupId: "G1", ownerSecret: sha256("x")}),
    {code: "permission-denied"});
  await notices.deleteNoticeGroup({groupId: "G1", ownerSecret});
  assert.ok(!store.docs.has("G1"));
});

test("the notice code never logs and never reads the caller's identity", () => {
  const source = fs.readFileSync(path.join(__dirname, "..", "notice.js"), "utf8");
  assert.ok(!/console\./.test(source), "notice.js has no log calls");
  const index = fs.readFileSync(path.join(__dirname, "..", "index.js"), "utf8");
  const part = index.slice(index.indexOf("function noticeCallable"), index.indexOf("exports.groupNotice"));
  assert.ok(!part.includes("context"), "the notice callable does not read context.auth");
  assert.ok(part.includes("enforceAppCheck: true"));
  const logs = part.match(/console\.[a-z]+\([^)]*\)/g) || [];
  for (const line of logs) {
    assert.ok(!/data|box|token|secret/i.test(line.replace(/notice \$\{name\} failed/, "")), `log is safe: ${line}`);
  }
});

test("refused alerts come back as codes with counts, never a token", async () => {
  const {notices, failing} = await setup();
  const tokenC = "token-of-phone-C-000000000000";
  failing.set(tokenA, "messaging/third-party-auth-error");
  failing.set(tokenB, "messaging/third-party-auth-error");
  failing.set(tokenC, `bad ${tokenC} text`);
  const result = await notices.groupNotice({groupId: "G1", joinSecret, box, tokens: [tokenA, tokenB, tokenC]});
  assert.deepStrictEqual(result, {sent: 0, failed: {"messaging/third-party-auth-error": 2, "other": 1}, dead: []});
  const text = JSON.stringify(result);
  for (const t of [tokenA, tokenB, tokenC]) assert.ok(!text.includes(t), "no token in the answer");
  assert.ok(!text.includes(box), "no box in the answer");
});

test("only short known code shapes leave the server", () => {
  assert.strictEqual(failureName("messaging/internal-error"), "messaging/internal-error");
  assert.strictEqual(failureName("Token abc:DEF is bad"), "other");
  assert.strictEqual(failureName(undefined), "other");
  assert.strictEqual(failureName("x".repeat(65)), "other");
});
