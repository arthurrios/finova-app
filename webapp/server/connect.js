/**
 * Keeps a person connected to their own Google Drive for weeks. Google gives a web page one hour at a time,
 * and only a server may ask for the next hour. So:
 *   1. /api/drive/start sends the person to Google, and Google sends them back to /api/drive/back;
 *   2. the long-lasting key that Google gives is locked here (AES-256-GCM) and handed to the browser;
 *   3. each hour the browser sends the locked key to /api/drive/key and gets a key for one hour.
 * Nothing is stored here, and no finance data passes through. A locked key works only for the login that made it,
 * while that login is signed in and on the list (gate.js checks both first).
 */

"use strict";

const crypto = require("crypto");

/** Nituva's own hidden folder, and only the files that Nituva made or the person chose. */
const SCOPES = ["https://www.googleapis.com/auth/drive.appdata", "https://www.googleapis.com/auth/drive.file"];
const DAY = 24 * 60 * 60 * 1000;
/** After this the person connects again. */
const LASTS = 60 * DAY;
const START_LASTS = 10 * 60 * 1000;
const TOKEN = "https://oauth2.googleapis.com/token";

/**
 * @param {string} lock 32 random bytes in base64
 * @param {string} use what it is for, so one kind can never stand in for another
 * @param {object} data
 * @return {string}
 */
function seal(lock, use, data) {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv("aes-256-gcm", Buffer.from(lock, "base64"), iv);
  c.setAAD(Buffer.from(use));
  return Buffer.concat([iv, c.update(JSON.stringify(data), "utf8"), c.final(), c.getAuthTag()]).toString("base64url");
}

/**
 * @param {string} lock
 * @param {string} use
 * @param {unknown} text
 * @return {object|null} null when it was not made here, for this use
 */
function unseal(lock, use, text) {
  try {
    const all = Buffer.from(String(text), "base64url");
    const c = crypto.createDecipheriv("aes-256-gcm", Buffer.from(lock, "base64"), all.subarray(0, 12), {authTagLength: 16});
    c.setAAD(Buffer.from(use));
    c.setAuthTag(all.subarray(-16));
    return JSON.parse(Buffer.concat([c.update(all.subarray(12, -16)), c.final()]).toString("utf8"));
  } catch {
    return null;
  }
}

/**
 * @param {object} deps
 * @param {function(): Promise<{id: string, secret: string, lock: string}|null>} deps.settings null = not set up
 * @param {Function} [deps.fetcher]
 * @param {function(): number} [deps.now]
 * @return {{ready: Function, get: Function, post: Function}}
 */
function createConnect({settings, fetcher = fetch, now = Date.now}) {
  const ask = async (fields) => {
    const r = await fetcher(TOKEN, {method: "POST", headers: {"content-type": "application/x-www-form-urlencoded"}, body: new URLSearchParams(fields).toString()});
    return {status: r.status, body: await r.json().catch(() => ({}))};
  };
  const backTo = (req) => {
    const host = (req.headers["x-forwarded-host"] || req.headers.host || "").split(",")[0].trim();
    return `${/^(localhost|127\.0\.0\.1)(:|$)/.test(host) ? "http" : "https"}://${host}/api/drive/back`;
  };

  /** The little window: tells the page that opened it, which waits on a channel of this same address, and closes. */
  const page = (res, tab, answer) => {
    const nonce = crypto.randomBytes(16).toString("base64");
    const data = JSON.stringify({tab, ...answer}).replace(/</g, "\\u003c");
    res.set({
      "Content-Security-Policy": `default-src 'none'; script-src 'nonce-${nonce}'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`,
      "Referrer-Policy": "no-referrer",
    });
    return res.type("text/html; charset=utf-8").send(`<!doctype html><meta name="viewport" content="width=device-width"><title>Nituva</title><p>You can close this window and go back to Nituva.</p><script nonce="${nonce}">history.replaceState(null,"","/api/drive/back");new BroadcastChannel("nituva-drive").postMessage(${data});setTimeout(()=>window.close(),150)</script>`);
  };

  return {
    ready: async () => !!await settings(),

    async get(req, res, who) {
      const s = await settings();
      if (!s) return res.status(404).json({error: "off"});
      if (req.path === "/api/drive/start") {
        const tab = String(req.query.tab || "").slice(0, 64);
        return res.redirect(302, `https://accounts.google.com/o/oauth2/v2/auth?${new URLSearchParams({
          client_id: s.id, redirect_uri: backTo(req), response_type: "code", scope: SCOPES.join(" "), login_hint: who.email || "",
          // Only these two make Google give the long-lasting key every time.
          access_type: "offline", prompt: "consent",
          state: seal(s.lock, `start ${who.uid}`, {tab, at: now()}),
        })}`);
      }
      const start = unseal(s.lock, `start ${who.uid}`, req.query.state);
      if (!start || now() - start.at > START_LASTS) return page(res, "", {error: "sign_in"});
      if (req.query.error || !req.query.code) return page(res, start.tab, {error: req.query.error === "access_denied" ? "closed" : "sign_in"});
      let r;
      try {
        r = await ask({grant_type: "authorization_code", code: String(req.query.code), client_id: s.id, client_secret: s.secret, redirect_uri: backTo(req)});
      } catch {
        return page(res, start.tab, {error: "network"});
      }
      if (r.status !== 200 || !r.body.access_token) return page(res, start.tab, {error: "sign_in"});
      // A person can leave a box empty in Google's window.
      if (!String(r.body.scope || "").split(" ").includes(SCOPES[0])) return page(res, start.tab, {error: "permission"});
      return page(res, start.tab, {
        key: r.body.access_token, seconds: Number(r.body.expires_in) || 3600,
        ...(r.body.refresh_token ? {locked: seal(s.lock, `drive ${who.uid}`, {key: r.body.refresh_token, at: now()})} : {}),
      });
    },

    /** One more hour. */
    async post(req, res, who) {
      const s = await settings();
      if (!s) return res.status(404).json({error: "off"});
      const mine = unseal(s.lock, `drive ${who.uid}`, req.body && req.body.locked);
      if (!mine || now() - mine.at > LASTS) return res.status(410).json({error: "connect_again"});
      let r;
      try {
        r = await ask({grant_type: "refresh_token", refresh_token: mine.key, client_id: s.id, client_secret: s.secret});
      } catch {
        return res.status(503).json({error: "network"});
      }
      if (r.status === 200 && r.body.access_token) return res.json({key: r.body.access_token, seconds: Number(r.body.expires_in) || 3600});
      // The person took the access away in their Google account, or it was not used for months.
      if (r.body.error === "invalid_grant") return res.status(410).json({error: "connect_again"});
      return res.status(503).json({error: "network"});
    },
  };
}

/**
 * Reads the settings from Google Secret Manager with this function's own account. webapp/stay-connected.sh makes them.
 * Without them the web works as before, one hour at a time.
 * @param {string} project
 * @param {Function} [fetcher]
 * @param {function(): number} [now]
 * @return {function(): Promise<object|null>}
 */
function fromSecretManager(project, fetcher = fetch, now = Date.now) {
  let kept = null;
  let until = 0;
  let asking = null;
  const read = async () => {
    try {
      const signal = AbortSignal.timeout(4000);
      const t = await fetcher("http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token", {headers: {"Metadata-Flavor": "Google"}, signal});
      const {access_token: token} = await t.json();
      const r = await fetcher(`https://secretmanager.googleapis.com/v1/projects/${project}/secrets/nituva-web-drive/versions/latest:access`, {headers: {authorization: `Bearer ${token}`}, signal});
      if (r.ok) {
        const s = JSON.parse(Buffer.from((await r.json()).payload.data, "base64").toString("utf8"));
        if (s.id && s.secret && Buffer.from(s.lock || "", "base64").length === 32) kept = s;
      }
    } catch {
      // Not set up, or no answer: what was read before stays.
    }
    until = now() + (kept ? 10 : 1) * 60 * 1000;
    return kept;
  };
  return () => {
    if (now() < until) return Promise.resolve(kept);
    asking = asking || read().finally(() => {
      asking = null;
    });
    return asking;
  };
}

module.exports = {createConnect, fromSecretManager, LASTS};
