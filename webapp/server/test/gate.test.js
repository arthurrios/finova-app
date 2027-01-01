"use strict";

const {test, beforeEach, afterEach} = require("node:test");
const assert = require("node:assert/strict");
const express = require("express");
const {createGate, COOKIE} = require("../gate");

const SECRET = "the app itself";
const files = new Map([
  ["/index.html", {body: Buffer.from(`<html>${SECRET}</html>`), type: "text/html; charset=utf-8"}],
  ["/assets/a.js", {body: Buffer.from(`/* ${SECRET} */`), type: "text/javascript; charset=utf-8"}],
]);
const NOW = 1_800_000_000_000;
const person = (more = {}) => ({
  email: "Arthur@Example.com", name: "A", email_verified: true, auth_time: NOW / 1000 - 10,
  firebase: {sign_in_provider: "google.com"}, ...more,
});

let server; let base; let list; let tokens; let clock;

beforeEach(async () => {
  clock = NOW;
  list = {"arthur@example.com": {features: ["groups"]}};
  tokens = {good: person()};
  const read = (kind) => async (value) => {
    const key = kind ? value.replace(kind, "") : value;
    if ((kind && !value.startsWith(kind)) || !tokens[key]) throw new Error("bad");
    return tokens[key];
  };
  const app = express();
  app.use(express.json());
  app.use(createGate({
    auth: {
      verifyIdToken: read(""), verifySessionCookie: read("cookie-"),
      createSessionCookie: async (t) => `cookie-${t}`,
    },
    tester: async (email) => list[email] || null, files, now: () => clock,
  }));
  await new Promise((done) => {
    server = app.listen(0, "127.0.0.1", done);
  });
  base = `http://127.0.0.1:${server.address().port}`;
});
afterEach(() => server.close());

const get = (path, cookie) => fetch(base + path, {redirect: "manual", headers: cookie ? {cookie: `x=1; ${COOKIE}=${cookie}`} : {}});
const post = (path, body, origin = base) => fetch(base + path, {
  method: "POST", body: JSON.stringify(body || {}),
  headers: {"content-type": "application/json", ...(origin ? {origin} : {})},
});

test("signed out: no page, file or unknown path gives anything of the app", async () => {
  for (const path of ["/", "/index.html", "/budgets", "/assets/a.js", "/assets/none.js", "/api/me"]) {
    const res = await get(path);
    assert.ok(!(await res.text()).includes(SECRET), path);
    assert.ok([302, 401].includes(res.status), path);
  }
  assert.equal((await get("/")).headers.get("location"), "/login");
});

test("a person on the list gets in, whatever the letter case of the e-mail", async () => {
  const res = await post("/api/session", {idToken: "good"});
  assert.equal(res.status, 200);
  const cookie = res.headers.get("set-cookie");
  for (const part of ["__session=cookie-good", "HttpOnly", "Secure", "SameSite=Lax"]) assert.ok(cookie.includes(part), part);
  for (const path of ["/", "/budgets", "/assets/a.js"]) assert.ok((await (await get(path, "cookie-good")).text()).includes(SECRET), path);
  assert.deepEqual(await (await get("/api/me", "cookie-good")).json(), {name: "A", email: "Arthur@Example.com", features: ["groups"], connect: false});
});

test("a person who is not on the list gets no cookie", async () => {
  tokens.other = person({email: "other@example.com"});
  const res = await post("/api/session", {idToken: "other"});
  assert.equal(res.status, 403);
  assert.equal((await res.json()).error, "not_on_list");
  assert.equal(res.headers.get("set-cookie"), null);
});

test("only a fresh Google sign-in with a verified e-mail counts", async () => {
  tokens.password = person({firebase: {sign_in_provider: "password"}});
  tokens.unverified = person({email_verified: false});
  tokens.old = person({auth_time: NOW / 1000 - 3600});
  assert.equal((await post("/api/session", {idToken: "password"})).status, 403);
  assert.equal((await post("/api/session", {idToken: "unverified"})).status, 403);
  assert.equal((await post("/api/session", {idToken: "old"})).status, 401);
  assert.equal((await post("/api/session", {idToken: "nonsense"})).status, 401);
  assert.equal((await post("/api/session", {})).status, 400);
});

test("another website can not open or close a session", async () => {
  assert.equal((await post("/api/session", {idToken: "good"}, "https://evil.example")).status, 403);
  assert.equal((await post("/api/session", {idToken: "good"}, null)).status, 403);
  assert.equal((await post("/api/logout", {}, "https://evil.example")).status, 403);
});

test("taken off the list: the app closes within a minute", async () => {
  assert.equal((await get("/", "cookie-good")).status, 200);
  delete list["arthur@example.com"];
  clock += 61_000;
  const res = await get("/", "cookie-good");
  assert.equal(res.headers.get("location"), "/login?closed=1");
  assert.ok(res.headers.get("set-cookie").includes("Max-Age=0"));
  assert.equal((await get("/assets/a.js", "cookie-good")).status, 302);
});

test("a broken cookie and a log out both end the session", async () => {
  assert.equal((await get("/", "cookie-forged")).headers.get("location"), "/login");
  assert.ok((await post("/api/logout")).headers.get("set-cookie").includes("Max-Age=0"));
});

test("nothing is kept by a shared cache or a search engine", async () => {
  for (const path of ["/", "/assets/a.js"]) {
    const res = await get(path, "cookie-good");
    assert.ok(res.headers.get("cache-control").startsWith("private"));
    assert.equal(res.headers.get("x-robots-tag"), "noindex, nofollow");
  }
});

test("Google's addresses are open only for a person with the drive feature", async () => {
  const policy = async (path, cookie) => (await get(path, cookie)).headers.get("content-security-policy");
  for (const p of [await policy("/", "cookie-good"), await policy("/")]) assert.ok(!p.includes("google"));
  clock += 61_000;
  list["arthur@example.com"].features = ["drive"];
  assert.match(await policy("/", "cookie-good"), /connect-src 'self' https:\/\/www\.googleapis\.com/);
  assert.ok(!(await policy("/")).includes("google"), "signed out");
});

test("hosting adds its own rules only to the sign-in page, because they replace the app's rules", () => {
  const {headers} = require("../../firebase.json").hosting;
  assert.deepEqual(headers.map((h) => h.source), ["/login", "/login-assets/**"]);
});
