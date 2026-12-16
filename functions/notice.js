/**
 * Group notices, end to end encrypted ("bank style"): the rules, with no Firebase in them.
 *
 * After a member's phone sends a change to a family group, it encrypts the notice (who, what,
 * title, amount, group) with the group key and calls `groupNotice`. We send a VISIBLE alert
 * (generic text, mutable-content) to the push addresses the phone gave us. On the receiving
 * iPhone, the Notification Service Extension decrypts the box and shows the detailed text.
 *
 * The server keeps NOTHING about people:
 *   noticeGroups/{groupId}: joinHash, ownerHash, windowStart, windowCount. That is all.
 * - No Firebase uid: the callable does not need a sign-in; App Check proves the call comes from
 *   the real app. The code never reads `context.auth`.
 * - No push addresses: the phone sends the other members' addresses with each call (they are in
 *   the encrypted group data, which only members can read). We use them and forget them.
 * - No member list: knowing the group secret is the membership proof
 *   (sha256(joinSecret) == joinHash). The secret is HMAC(groupKey, "wake-join"); we never see the key.
 * - The maker is skipped by the maker's phone: it leaves its own addresses out.
 * - The box is padded to one fixed size, so its length says nothing. We never log it.
 * - Logs: counts and error codes only. Never the box, a secret, a token or a group id list.
 *
 * Takes its storage, push sender and clock from `deps`, so tests run it with fakes
 * (functions/test/notice.test.js). index.js wires the real ones.
 */

"use strict";

const crypto = require("crypto");
const {RelayError} = require("./relay");

/** The box is 1,536 padded bytes + 12 nonce + 16 tag = 1,564 bytes = 2,088 base64 characters. */
const BOX_LENGTH = 2088;
const BOX_PATTERN = /^[A-Za-z0-9+/]+={0,2}$/;
const ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const HEX_64 = /^[0-9a-f]{64}$/;
/** A family is small; this also caps what one call can send. */
const MAX_TOKENS = 40;
/** Notices per group per window. A burst of edits is one notice per sync run on the phone. */
const WINDOW_MS = 60 * 1000;
const MAX_PER_WINDOW = 20;
/** Apple and Google keep an undelivered alert at most this long. */
const EXPIRY_SECONDS = 60 * 60;
/** The generic text, from the app's own strings. The extension replaces it. */
const ALERT_LOC_KEY = "groups.push.alert.body";

/**
 * @param {string} text any text
 * @return {string} lowercase hex SHA-256
 */
function sha256(text) {
  return crypto.createHash("sha256").update(text, "utf8").digest("hex");
}

/**
 * @param {*} value input
 * @return {string} the checked group id
 */
function checkGroupId(value) {
  if (typeof value !== "string" || !ID_PATTERN.test(value)) {
    throw new RelayError("invalid-argument", "bad groupId");
  }
  return value;
}

/**
 * @param {*} value input
 * @param {string} name field name
 * @return {string} the checked 64-hex value
 */
function checkHex(value, name) {
  if (typeof value !== "string" || !HEX_64.test(value)) {
    throw new RelayError("invalid-argument", `bad ${name}`);
  }
  return value;
}

/**
 * @param {*} value input
 * @return {Array<string>} the distinct push addresses
 */
function checkTokens(value) {
  if (!Array.isArray(value) || value.length === 0 || value.length > MAX_TOKENS) {
    throw new RelayError("invalid-argument", "bad tokens");
  }
  for (const token of value) {
    if (typeof token !== "string" || token.length < 20 || token.length > 4096) {
      throw new RelayError("invalid-argument", "bad tokens");
    }
  }
  return [...new Set(value)];
}

/**
 * @param {*} value input
 * @return {string} the checked box
 */
function checkBox(value) {
  if (typeof value !== "string" || value.length !== BOX_LENGTH || !BOX_PATTERN.test(value)) {
    throw new RelayError("invalid-argument", "bad box");
  }
  return value;
}

/**
 * The push: a visible alert with the generic text, the box for the extension, and a short life.
 * @param {string} box the encrypted notice
 * @param {number} nowMs the clock
 * @return {object} the FCM message fields (without tokens)
 */
function alertMessage(box, nowMs) {
  return {
    apns: {
      headers: {
        "apns-priority": "10",
        "apns-push-type": "alert",
        "apns-expiration": String(Math.floor(nowMs / 1000) + EXPIRY_SECONDS),
      },
      payload: {
        "aps": {"alert": {"loc-key": ALERT_LOC_KEY}, "sound": "default", "mutable-content": 1},
        "nb": box,
      },
    },
    android: {priority: "high", ttl: EXPIRY_SECONDS * 1000, data: {type: "group-notice", nb: box}},
  };
}

/**
 * The quiet push of a View only member's push address to the owner's phones: no alert, no sound,
 * the app wakes in the background and opens the box with the group key (`kind: "address"`).
 * @param {string} box the encrypted address
 * @param {number} nowMs the clock
 * @return {object} the FCM message fields (without tokens)
 */
function addressMessage(box, nowMs) {
  return {
    apns: {
      headers: {
        "apns-priority": "5",
        "apns-push-type": "background",
        "apns-expiration": String(Math.floor(nowMs / 1000) + EXPIRY_SECONDS),
      },
      payload: {"aps": {"content-available": 1}, "nb": box, "nk": "address"},
    },
    android: {priority: "normal", ttl: EXPIRY_SECONDS * 1000, data: {type: "group-address", nb: box}},
  };
}

/** FCM codes that mean the push address is gone for good. */
const DEAD_CODES = new Set(["messaging/registration-token-not-registered", "messaging/invalid-registration-token"]);

/**
 * A send error code as it may leave the server: a short known shape, else "other". So no token or
 * message text can ride in the answer or a log.
 * @param {*} code the error code from FCM
 * @return {string} e.g. "messaging/third-party-auth-error"
 */
function failureName(code) {
  return typeof code === "string" && /^[a-z0-9/_-]{1,64}$/.test(code) ? code : "other";
}

/**
 * Makes the notice relay with its dependencies.
 * @param {object} deps store ({get, create, update, remove, countInWindow}), send(tokens, message) -> per
 *   token null (delivered) or an FCM error code, now()
 * @return {object} the notice actions
 */
function makeNotices(deps) {
  const {store, send} = deps;
  const now = deps.now || (() => Date.now());

  /**
   * @param {string} groupId group
   * @return {Promise<object>} the stored group
   */
  async function group(groupId) {
    const doc = await store.get(groupId);
    if (!doc) throw new RelayError("not-found", "no such group");
    return doc;
  }

  /**
   * @param {object} doc stored group
   * @param {*} ownerSecret input
   */
  function checkOwner(doc, ownerSecret) {
    if (sha256(checkHex(ownerSecret, "ownerSecret")) !== doc.ownerHash) {
      throw new RelayError("permission-denied", "not the owner");
    }
  }

  return {
    /**
     * The owner's phone puts the group on the notice relay. Sent again safely: the same owner
     * gets "ok"; a different owner secret can not take the group.
     * @param {object} data {groupId, joinHash, ownerHash}
     * @return {Promise<object>} the answer
     */
    async registerNoticeGroup(data) {
      const groupId = checkGroupId(data.groupId);
      const joinHash = checkHex(data.joinHash, "joinHash");
      const ownerHash = checkHex(data.ownerHash, "ownerHash");
      const created = await store.create(groupId, {joinHash, ownerHash, windowStart: 0, windowCount: 0});
      if (created) return {ok: true};
      const doc = await group(groupId);
      if (doc.ownerHash !== ownerHash) throw new RelayError("already-exists", "group taken");
      if (doc.joinHash !== joinHash) await store.update(groupId, {joinHash});
      return {ok: true};
    },

    /**
     * The owner changed the group key (a member was removed): the old secret stops working.
     * @param {object} data {groupId, ownerSecret, joinHash}
     * @return {Promise<object>} the answer
     */
    async rotateNoticeKey(data) {
      const groupId = checkGroupId(data.groupId);
      const joinHash = checkHex(data.joinHash, "joinHash");
      checkOwner(await group(groupId), data.ownerSecret);
      await store.update(groupId, {joinHash});
      return {ok: true};
    },

    /**
     * The group was deleted.
     * @param {object} data {groupId, ownerSecret}
     * @return {Promise<object>} the answer
     */
    async deleteNoticeGroup(data) {
      const groupId = checkGroupId(data.groupId);
      const doc = await store.get(groupId);
      if (!doc) return {ok: true};
      checkOwner(doc, data.ownerSecret);
      await store.remove(groupId);
      return {ok: true};
    },

    /**
     * A member's phone sent a change: alert the other members' phones. With `kind: "address"`, a
     * View only member's phone (it can not write to the group) sends its own push address to the
     * owner's phones, as a quiet background push.
     * @param {object} data {groupId, joinSecret, box, tokens, kind?: "alert" | "address"}
     * @return {Promise<object>} {sent: delivered count, failed: {error code: count}, dead: indexes into
     *   `tokens` that FCM says are gone}. Codes and counts only: never a token or the box.
     */
    async groupNotice(data) {
      const groupId = checkGroupId(data.groupId);
      const joinSecret = checkHex(data.joinSecret, "joinSecret");
      const box = checkBox(data.box);
      const tokens = checkTokens(data.tokens);
      const kind = data.kind === undefined ? "alert" : data.kind;
      if (kind !== "alert" && kind !== "address") throw new RelayError("invalid-argument", "bad kind");
      const doc = await group(groupId);
      if (sha256(joinSecret) !== doc.joinHash) throw new RelayError("permission-denied", "wrong proof");
      const at = now();
      const allowed = await store.countInWindow(groupId, (state) => {
        const fresh = at - (state.windowStart || 0) >= WINDOW_MS;
        const count = fresh ? 1 : (state.windowCount || 0) + 1;
        const windowStart = fresh ? at : state.windowStart;
        return {state: {windowStart, windowCount: count}, allowed: count <= MAX_PER_WINDOW};
      });
      if (!allowed) throw new RelayError("resource-exhausted", "too many notices");
      const message = kind === "address" ? addressMessage(box, at) : alertMessage(box, at);
      const codes = await send(tokens, message) || [];
      const original = data.tokens;
      const failed = {};
      const dead = [];
      let sent = 0;
      tokens.forEach((token, i) => {
        const code = codes[i];
        if (!code) {
          sent += 1;
          return;
        }
        const name = failureName(code);
        failed[name] = (failed[name] || 0) + 1;
        if (DEAD_CODES.has(code)) {
          const index = original.indexOf(token);
          if (index >= 0) dead.push(index);
        }
      });
      return {sent, failed, dead};
    },
  };
}

module.exports = {makeNotices, alertMessage, addressMessage, failureName,
  BOX_LENGTH, MAX_TOKENS, MAX_PER_WINDOW, WINDOW_MS, EXPIRY_SECONDS,
  ALERT_LOC_KEY};
