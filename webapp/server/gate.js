/**
 * The door of the private web test. Nothing of the app leaves the server before these checks:
 *   1. the person signed in with Google (Firebase ID token, e-mail verified, signed in just now);
 *   2. the e-mail is on the list (Firestore `webTesters/{email in lower case}`).
 * After that the browser holds only a session cookie that scripts can not read. The list is read
 * again while the person uses the app, so taking someone off the list closes the app for them.
 *
 * Auth, list, files and clock come from outside, so the tests run with no Firebase
 * (server/test/gate.test.js). index.js connects the real ones.
 */

"use strict";

const fs = require("fs");
const path = require("path");

/** Firebase Hosting passes only the cookie with this exact name on to a function. */
const COOKIE = "__session";
/** The longest Google allows. Taking someone off the list still closes the app for them at once. */
const SESSION_MS = 14 * 24 * 60 * 60 * 1000;
/** A token older than this is not "signed in just now". */
const FRESH_SECONDS = 5 * 60;
/** How long an answer of the list is reused, per server. */
const LIST_CACHE_MS = 60 * 1000;

const TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".ttf": "font/ttf",
  ".woff2": "font/woff2",
  ".json": "application/json; charset=utf-8",
};

/**
 * What the pages may load and talk to. Only a person with the "drive" feature gets the Google
 * addresses: the sign-in window, and the reading of their own Drive from their own browser.
 * @param {boolean} drive true for the "drive" feature
 * @return {string} the header
 */
const csp = (drive) => [
  "default-src 'self'",
  ...(drive ? [
    "script-src 'self' https://apis.google.com",
    "connect-src 'self' https://www.googleapis.com https://identitytoolkit.googleapis.com https://securetoken.googleapis.com",
    "frame-src https://mybudget-9ac94.firebaseapp.com",
  ] : []),
  "img-src 'self' data:",
  // React sets sizes and colors through the style attribute of each element.
  "style-src 'self' 'unsafe-inline'",
  "object-src 'none'",
  "base-uri 'none'",
  "form-action 'self'",
  "frame-ancestors 'none'",
].join("; ");

/**
 * Reads the built app into memory. Only these exact paths can ever be served.
 * @param {string} dir folder with index.html
 * @return {Map<string, {body: Buffer, type: string}>} files by URL path
 */
function loadFiles(dir) {
  const files = new Map();
  const walk = (folder) => {
    for (const entry of fs.readdirSync(folder, {withFileTypes: true})) {
      const full = path.join(folder, entry.name);
      if (entry.isDirectory()) {
        walk(full);
      } else {
        const type = TYPES[path.extname(entry.name)];
        if (type) files.set("/" + path.relative(dir, full).split(path.sep).join("/"), {body: fs.readFileSync(full), type});
      }
    }
  };
  walk(dir);
  if (!files.has("/index.html")) throw new Error(`no built app in ${dir}: run npm run build in webapp/client`);
  return files;
}

/**
 * @param {string|undefined} header the Cookie header
 * @return {string} the session cookie, or ""
 */
function sessionFrom(header) {
  for (const part of (header || "").split(";")) {
    const at = part.indexOf("=");
    if (at > 0 && part.slice(0, at).trim() === COOKIE) return part.slice(at + 1).trim();
  }
  return "";
}

/**
 * @param {object} req request
 * @return {boolean} true when a page of this same address made the request
 */
function sameOrigin(req) {
  const host = (req.headers["x-forwarded-host"] || req.headers.host || "").split(",")[0].trim();
  try {
    return new URL(req.headers.origin || "").host === host;
  } catch {
    return false;
  }
}

/**
 * @param {object} deps
 * @param {{verifyIdToken: Function, createSessionCookie: Function, verifySessionCookie: Function}} deps.auth Firebase Auth
 * @param {function(string): Promise<{features: string[]}|null>} deps.tester the list: null = not on it
 * @param {Map<string, {body: Buffer, type: string}>} deps.files the built app
 * @param {{ready: Function, get: Function, post: Function}} [deps.connect] staying connected to Google Drive (connect.js)
 * @param {function(): number} [deps.now] clock in ms
 * @param {boolean} [deps.secure] false only for a local run without https
 * @return {function(object, object): Promise<void>} request handler
 */
function createGate({auth, tester, files, connect, now = Date.now, secure = true}) {
  const cache = new Map();

  const lookup = async (email, fresh) => {
    const hit = cache.get(email);
    if (!fresh && hit && now() - hit.at < LIST_CACHE_MS) return hit.entry;
    const entry = await tester(email);
    cache.set(email, {entry, at: now()});
    return entry;
  };

  const setCookie = (res, value, maxAgeMs) => res.set("Set-Cookie",
      `${COOKIE}=${value}; Max-Age=${Math.floor(maxAgeMs / 1000)}; Path=/; HttpOnly; SameSite=Lax${secure ? "; Secure" : ""}`);

  const openSession = async (req, res) => {
    const idToken = req.body && req.body.idToken;
    if (typeof idToken !== "string" || !idToken) return res.status(400).json({error: "no_token"});
    let who;
    try {
      who = await auth.verifyIdToken(idToken, true);
    } catch {
      return res.status(401).json({error: "bad_token"});
    }
    const provider = who.firebase && who.firebase.sign_in_provider;
    if (provider !== "google.com" || who.email_verified !== true || !who.email) {
      return res.status(403).json({error: "google_only"});
    }
    if (now() / 1000 - who.auth_time > FRESH_SECONDS) return res.status(401).json({error: "sign_in_again"});
    if (!await lookup(who.email.toLowerCase(), true)) return res.status(403).json({error: "not_on_list"});
    setCookie(res, await auth.createSessionCookie(idToken, {expiresIn: SESSION_MS}), SESSION_MS);
    return res.json({ok: true});
  };

  return async function gate(req, res) {
    res.set({
      "Cache-Control": "private, no-store",
      "X-Robots-Tag": "noindex, nofollow",
      "X-Content-Type-Options": "nosniff",
      // Google may ask which site a request comes from. It gets the address of the site, never the page.
      "Referrer-Policy": "strict-origin-when-cross-origin",
      "Content-Security-Policy": csp(false),
    });

    if (req.method === "POST") {
      if (!sameOrigin(req)) return res.status(403).json({error: "wrong_origin"});
      if (req.path === "/api/session") return openSession(req, res);
      if (req.path === "/api/logout") {
        setCookie(res, "", 0);
        return res.json({ok: true});
      }
      if (req.path !== "/api/drive/key") return res.status(404).json({error: "not_found"});
    } else if (req.method !== "GET" && req.method !== "HEAD") return res.status(405).json({error: "method"});

    const api = req.path.startsWith("/api/");
    const turnAway = (reason) => {
      if (api) return res.status(401).json({error: reason});
      return res.redirect(302, reason === "not_on_list" ? "/login?closed=1" : "/login");
    };

    const cookie = sessionFrom(req.headers.cookie);
    if (!cookie) return turnAway("signed_out");
    let who;
    try {
      who = await auth.verifySessionCookie(cookie);
    } catch {
      setCookie(res, "", 0);
      return turnAway("signed_out");
    }
    const entry = await lookup((who.email || "").toLowerCase(), false);
    if (!entry) {
      setCookie(res, "", 0);
      return turnAway("not_on_list");
    }

    if (entry.features.includes("drive")) res.set("Content-Security-Policy", csp(true));
    const drive = !!connect && entry.features.includes("drive");
    if (req.method === "POST") return drive ? connect.post(req, res, who) : res.status(404).json({error: "not_found"});
    if (req.path === "/api/me") return res.json({id: who.uid, name: who.name || who.email, email: who.email, features: entry.features, connect: drive && await connect.ready()});
    if (drive && (req.path === "/api/drive/start" || req.path === "/api/drive/back")) return connect.get(req, res, who);
    if (api) return res.status(404).json({error: "not_found"});

    const file = files.get(req.path);
    // A page address such as /budgets has no file of its own: the app itself shows it.
    if (!file && path.extname(req.path)) return res.status(404).type("text/plain").send("Not found");
    const {body, type} = file || files.get("/index.html");
    // Files under /assets have their content in the name, so the person's own browser may keep them.
    if (file && req.path.startsWith("/assets/")) res.set("Cache-Control", "private, max-age=604800, immutable");
    return res.type(type).send(body);
  };
}

module.exports = {createGate, loadFiles, sessionFrom, COOKIE};
