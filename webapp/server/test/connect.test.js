"use strict";

const {test, beforeEach, afterEach} = require("node:test");
const assert = require("node:assert/strict");
const express = require("express");
const {createGate, COOKIE} = require("../gate");
const {createConnect, fromSecretManager, LASTS} = require("../connect");

const NOW = 1_800_000_000_000;
const SETTINGS = {id: "client", secret: "hush", lock: Buffer.alloc(32, 7).toString("base64")};
const ALL = "https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/drive.appdata";
let server; let base; let clock; let settings; let google; let asked;

beforeEach(async () => {
  clock = NOW; settings = SETTINGS; asked = [];
  google = () => [200, {access_token: "hour", expires_in: 3599, refresh_token: "weeks", scope: ALL}];
  const list = {"ana@e.com": {features: ["drive"]}, "bia@e.com": {features: ["drive"]}, "cai@e.com": {features: []}};
  const app = express();
  app.use(express.json());
  app.use(createGate({
    auth: {verifySessionCookie: async (c) => {
      if (!list[`${c}@e.com`]) throw new Error("bad");
      return {uid: c, email: `${c}@e.com`};
    }},
    tester: async (e) => list[e] || null, files: new Map([["/index.html", {body: Buffer.from("app"), type: "text/html"}]]), now: () => clock,
    connect: createConnect({settings: async () => settings, now: () => clock, fetcher: async (url, o) => {
      asked.push(Object.fromEntries(new URLSearchParams(o.body)));
      const [status, body] = google();
      return {status, json: async () => body};
    }}),
  }));
  await new Promise((done) => {
    server = app.listen(0, "127.0.0.1", done);
  });
  base = `http://127.0.0.1:${server.address().port}`;
});
afterEach(() => server.close());

const get = (path, who = "ana") => fetch(base + path, {redirect: "manual", headers: who ? {cookie: `${COOKIE}=${who}`} : {}});
const renew = (locked, who = "ana", origin = base) => fetch(`${base}/api/drive/key`, {method: "POST", body: JSON.stringify({locked}), headers: {"content-type": "application/json", origin, ...(who ? {cookie: `${COOKIE}=${who}`} : {})}});
const begin = async (who) => new URL((await get("/api/drive/start?tab=t1", who)).headers.get("location")).searchParams;
const back = async (state, more = "&code=c1", who = "ana") => {
  const r = await get(`/api/drive/back?state=${encodeURIComponent(state)}${more}`, who);
  const text = await r.text();
  return {r, text, said: JSON.parse(/postMessage\((.*?)\);setTimeout/.exec(text)[1])};
};
const connected = async () => (await back((await begin()).get("state"))).said.locked;

test("connects for weeks: Google's long key leaves the server only when locked", async () => {
  const to = await begin();
  assert.deepEqual([to.get("access_type"), to.get("prompt"), to.get("redirect_uri"), to.get("login_hint")], ["offline", "consent", `${base}/api/drive/back`, "ana@e.com"]);
  const {r, text, said} = await back(to.get("state"));
  assert.deepEqual([said.tab, said.key, said.seconds], ["t1", "hour", 3599]);
  assert.ok(!/weeks|hush/.test(text + Buffer.from(said.locked, "base64url").toString("latin1")));
  assert.match(r.headers.get("content-security-policy"), /default-src 'none'; script-src 'nonce-/);
  assert.equal(r.headers.get("referrer-policy"), "no-referrer");
  google = () => [200, {access_token: "next", expires_in: 3599}];
  const again = await renew(said.locked);
  assert.deepEqual(await again.json(), {key: "next", seconds: 3599});
  assert.equal(asked.at(-1).refresh_token, "weeks");
});

test("a locked key works only for its own login, signed in, from this site, and not for ever", async () => {
  const locked = await connected();
  assert.equal((await renew(locked, "bia")).status, 410);
  assert.equal((await renew(locked, "")).status, 401);
  assert.equal((await renew(locked, "cai")).status, 404);
  assert.equal((await renew(locked, "ana", "https://evil.example")).status, 403);
  assert.equal((await renew(locked.slice(0, -4) + "AAAA")).status, 410);
  assert.equal((await renew("")).status, 410);
  clock += LASTS + 1;
  assert.equal((await renew(locked)).status, 410);
  assert.equal(asked.length, 1);
});

test("an answer from Google counts only for the login that asked, for ten minutes", async () => {
  const state = (await begin()).get("state");
  assert.equal((await back(state, "&code=c1", "bia")).said.error, "sign_in");
  assert.equal((await back("made-up")).said.error, "sign_in");
  // What was made for one use can not be used for the other.
  assert.equal((await back(await connected())).said.error, "sign_in");
  clock += 11 * 60 * 1000;
  assert.equal((await back(state)).said.error, "sign_in");
});

test("says what went wrong", async () => {
  const state = (await begin()).get("state");
  assert.equal((await back(state, "&error=access_denied")).said.error, "closed");
  google = () => [200, {access_token: "hour", refresh_token: "weeks", scope: ALL.split(" ")[0]}];
  assert.equal((await back(state)).said.error, "permission");
  google = () => [400, {error: "invalid_grant"}];
  assert.equal((await back(state)).said.error, "sign_in");
  google = () => [200, {access_token: "hour", refresh_token: "weeks", scope: ALL}];
  const locked = await connected();
  google = () => [400, {error: "invalid_grant"}];
  assert.equal((await renew(locked)).status, 410);
  google = () => [500, {}];
  assert.equal((await renew(locked)).status, 503);
  google = () => {
    throw new Error("down");
  };
  assert.equal((await renew(locked)).status, 503);
});

test("not set up: the web knows, and works as before", async () => {
  assert.equal((await (await get("/api/me")).json()).connect, true);
  assert.equal((await (await get("/api/me", "cai")).json()).connect, false);
  settings = null;
  assert.equal((await (await get("/api/me")).json()).connect, false);
  assert.equal((await get("/api/drive/start")).status, 404);
  assert.equal((await get("/api/drive/start", "")).status, 401);
});

test("the settings are read once, and a wrong one is not used", async () => {
  let n = 0; let t = 0; let value = SETTINGS;
  const read = fromSecretManager("p", async (url) => {
    n++;
    return url.startsWith("http://metadata") ? {json: async () => ({access_token: "a"})} : {ok: !!value, json: async () => ({payload: {data: Buffer.from(JSON.stringify(value)).toString("base64")}})};
  }, () => t);
  assert.deepEqual(await Promise.all([read(), read()]), [SETTINGS, SETTINGS]);
  assert.equal(n, 2);
  // No answer later: what was read before stays.
  value = null; t = 11 * 60 * 1000;
  assert.deepEqual(await read(), SETTINGS);
  const bad = fromSecretManager("p", async (url) => (url.startsWith("http://metadata") ? {json: async () => ({})} : {ok: true, json: async () => ({payload: {data: Buffer.from(JSON.stringify({...SETTINGS, lock: "short"})).toString("base64")}})}));
  assert.equal(await bad(), null);
});
