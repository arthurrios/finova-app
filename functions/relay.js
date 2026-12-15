/**
 * Group wake-up relay: the rules, with no Firebase in them (docs/group-wakeup-relay-plan.md).
 *
 * Google Drive can not push to a phone. After a phone sends changes to a Drive group (or to its
 * own personal Drive space), it calls us; we send a data-only push to the other phones:
 * {type: "group-wake", g: <group id>} or {type: "account-wake"}. No names, no amounts, no titles.
 *
 * Everything here takes its storage, push sender, task queue and clock from `deps`, so the tests
 * run it with in-memory fakes (functions/test/relay.test.js). index.js wires the real ones.
 *
 * Stored (Firestore, closed to every app; only these functions write it):
 *   relayGroups/{groupId}: ownerUid, joinHash, members (uids, in join order), lastSent, pending,
 *                          pendingSkip, taskQueued
 *   relayGroups/{groupId}/devices/{tokenHash}: uid, token, platform, updatedAt
 *   relayAccounts/{uid}: lastSent, pending, pendingSkip, taskQueued
 *   relayAccounts/{uid}/devices/{tokenHash}: uid, token, platform, updatedAt
 */

"use strict";

const crypto = require("crypto");

/** Wake-ups per group (or per account) are at most one per window. */
const WINDOW_MS = 30 * 1000;
const ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const HEX_64 = /^[0-9a-f]{64}$/;

/** An error the callable function turns into an HTTPS error code. */
class RelayError extends Error {
  /**
   * @param {string} code callable error code
   * @param {string} message text for logs
   */
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

/**
 * @param {string} text any text
 * @return {string} lowercase hex SHA-256
 */
function sha256(text) {
  return crypto.createHash("sha256").update(text, "utf8").digest("hex");
}

/**
 * The join secret a phone derives from the group key (the server never sees the key).
 * @param {Buffer} groupKey the 32-byte group key
 * @return {string} lowercase hex HMAC-SHA256(key, "wake-join")
 */
function joinSecretFor(groupKey) {
  return crypto.createHmac("sha256", groupKey).update("wake-join", "utf8").digest("hex");
}

/**
 * @param {string} token an FCM push address
 * @return {string} the device document id
 */
function tokenHash(token) {
  return sha256(token);
}

/**
 * @param {*} value input
 * @param {string} name field name
 * @return {string} the checked id
 */
function checkId(value, name) {
  if (typeof value !== "string" || !ID_PATTERN.test(value)) {
    throw new RelayError("invalid-argument", `bad ${name}`);
  }
  return value;
}

/**
 * @param {*} value input
 * @return {string} the checked push address
 */
function checkToken(value) {
  if (typeof value !== "string" || value.length < 20 || value.length > 4096) {
    throw new RelayError("invalid-argument", "bad token");
  }
  return value;
}

/**
 * @param {*} value input
 * @return {string} ios or android
 */
function checkPlatform(value) {
  return value === "android" ? "android" : "ios";
}

/**
 * @param {string|undefined} uid the caller's Firebase uid
 * @return {string} the uid
 */
function signedIn(uid) {
  if (!uid) throw new RelayError("unauthenticated", "sign in first");
  return uid;
}

/**
 * Makes the relay with its dependencies.
 * @param {object} deps store, send(tokens, data) -> dead tokens, enqueue(payload, delaySeconds), now()
 * @return {object} the relay actions
 */
function makeRelay(deps) {
  const {store, send, enqueue} = deps;
  const now = deps.now || (() => Date.now());

  /**
   * @param {string} groupId group
   * @param {string} uid caller
   * @return {Promise<object>} the group doc, if the caller is an active member
   */
  async function memberGroup(groupId, uid) {
    const group = await store.getGroup(groupId);
    if (!group || !(group.members || []).includes(uid)) {
      throw new RelayError("permission-denied", "not a member");
    }
    return group;
  }

  /**
   * Sends to devices and removes the ones FCM says are dead.
   * @param {Array<object>} devices device docs ({hash, token})
   * @param {object} data push data
   * @param {Function} removeDead called with each dead hash
   * @return {Promise<number>} devices sent to
   */
  async function sendTo(devices, data, removeDead) {
    if (devices.length === 0) return 0;
    const dead = await send(devices.map((d) => d.token), data) || [];
    for (const token of dead) await removeDead(tokenHash(token));
    return devices.length;
  }

  /**
   * The rate limit with a trailing send: a call in the window marks `pending`; one task at the
   * window end sends once more, so the last change is never lost.
   * @param {string} kind group or account
   * @param {string} id group id or uid
   * @param {string} skip the caller's token hash (not woken), or ""
   * @return {Promise<object>} what happened: {sent, queued}
   */
  async function wake(kind, id, skip) {
    const at = now();
    const decision = await store.updateLimit(kind, id, (state) => {
      const last = state.lastSent || 0;
      if (at - last >= WINDOW_MS) {
        return {state: {...state, lastSent: at, pending: false, pendingSkip: ""}, action: "send"};
      }
      // In the window: one trailing send. Two different callers in one window: nobody is skipped.
      const pendingSkip = state.pending ? (state.pendingSkip === skip ? skip : "") : skip;
      const next = {...state, pending: true, pendingSkip, taskQueued: true};
      const delay = Math.ceil((last + WINDOW_MS - at) / 1000);
      return {state: next, action: state.taskQueued ? "wait" : "queue", delay};
    });
    if (decision.action === "send") return {sent: await deliver(kind, id, skip), queued: false};
    if (decision.action === "queue") await enqueue({kind, id}, Math.max(1, decision.delay));
    return {sent: 0, queued: decision.action === "queue"};
  }

  /**
   * @param {string} kind group or account
   * @param {string} id group id or uid
   * @param {string} skip token hash not to wake
   * @return {Promise<number>} devices woken
   */
  async function deliver(kind, id, skip) {
    if (kind === "group") {
      const devices = (await store.listGroupDevices(id)).filter((d) => d.hash !== skip);
      return sendTo(devices, {type: "group-wake", g: id}, (hash) => store.deleteGroupDevice(id, hash));
    }
    const devices = (await store.listAccountDevices(id)).filter((d) => d.hash !== skip);
    return sendTo(devices, {type: "account-wake"}, (hash) => store.deleteAccountDevice(id, hash));
  }

  /**
   * Removes a uid from a group with its devices; moves ownership to the member who joined first.
   * The doc goes when nobody is left.
   * @param {string} groupId group
   * @param {string} uid member leaving
   * @return {Promise<void>}
   */
  async function dropMember(groupId, uid) {
    const group = await store.getGroup(groupId);
    if (!group) return;
    await store.deleteGroupDevicesOfUid(groupId, uid);
    const members = (group.members || []).filter((m) => m !== uid);
    if (members.length === 0) {
      await store.deleteGroup(groupId);
      return;
    }
    const ownerUid = group.ownerUid === uid ? members[0] : group.ownerUid;
    await store.putGroup(groupId, {...group, members, ownerUid});
  }

  /**
   * Deletes a group: its other members' phones get one last wake-up (they pull, find the folder
   * gone and remove their copy), then the doc and every device entry go.
   * @param {string} groupId group
   * @param {string} byUid the owner who deletes it; that owner's phones are not woken
   * @return {Promise<number>} phones woken
   */
  async function removeGroup(groupId, byUid) {
    const devices = (await store.listGroupDevices(groupId)).filter((d) => d.uid !== byUid);
    const woken = await sendTo(devices, {type: "group-wake", g: groupId}, () => Promise.resolve());
    await store.deleteGroup(groupId);
    return woken;
  }

  return {
    /**
     * Owner's phone, when the Drive group is made.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async createRelayGroup(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      if (!HEX_64.test(data.joinHash || "")) throw new RelayError("invalid-argument", "bad joinHash");
      const existing = await store.getGroup(groupId);
      if (existing && existing.ownerUid !== uid) throw new RelayError("already-exists", "group taken");
      await store.putGroup(groupId, {
        ownerUid: uid, joinHash: data.joinHash,
        members: existing ? existing.members : [uid],
        lastSent: 0, pending: false, pendingSkip: "", taskQueued: false,
      });
      return {ok: true};
    },

    /**
     * A joiner proves the group key with HMAC(key, "wake-join"); the server checks its hash.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async joinRelayGroup(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      const secret = typeof data.joinSecret === "string" ? data.joinSecret : "";
      const group = await store.getGroup(groupId);
      if (!group || !HEX_64.test(secret) || sha256(secret) !== group.joinHash) {
        throw new RelayError("permission-denied", "wrong join proof");
      }
      if (!group.members.includes(uid)) {
        await store.putGroup(groupId, {...group, members: [...group.members, uid]});
      }
      return {ok: true};
    },

    /**
     * Relay action registerGroupDevice.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async registerGroupDevice(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      const token = checkToken(data.token);
      await memberGroup(groupId, uid);
      const device = {uid, token, platform: checkPlatform(data.platform), updatedAt: now()};
      await store.putGroupDevice(groupId, tokenHash(token), device);
      return {ok: true};
    },

    /**
     * One login, no group: the personal Drive space wakes this login's other phones.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async registerAccountDevice(uid, data) {
      signedIn(uid);
      const token = checkToken(data.token);
      const device = {uid, token, platform: checkPlatform(data.platform), updatedAt: now()};
      await store.putAccountDevice(uid, tokenHash(token), device);
      return {ok: true};
    },

    /**
     * Relay action groupChanged.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async groupChanged(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      await memberGroup(groupId, uid);
      const skip = typeof data.token === "string" && data.token ? tokenHash(data.token) : "";
      return wake("group", groupId, skip);
    },

    /**
     * Relay action accountChanged.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async accountChanged(uid, data) {
      signedIn(uid);
      const skip = typeof data.token === "string" && data.token ? tokenHash(data.token) : "";
      return wake("account", uid, skip);
    },

    /**
     * Relay action leaveRelayGroup.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async leaveRelayGroup(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      await memberGroup(groupId, uid);
      await dropMember(groupId, uid);
      return {ok: true};
    },

    /**
     * Relay action removeRelayMember.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async removeRelayMember(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      const target = checkId(data.uid, "uid");
      const group = await memberGroup(groupId, uid);
      if (group.ownerUid !== uid) throw new RelayError("permission-denied", "owner only");
      if (target === uid) throw new RelayError("invalid-argument", "use leave");
      await dropMember(groupId, target);
      return {ok: true};
    },

    /**
     * Relay action rotateJoinSecret.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async rotateJoinSecret(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      if (!HEX_64.test(data.joinHash || "")) throw new RelayError("invalid-argument", "bad joinHash");
      const group = await memberGroup(groupId, uid);
      if (group.ownerUid !== uid) throw new RelayError("permission-denied", "owner only");
      await store.putGroup(groupId, {...group, joinHash: data.joinHash});
      return {ok: true};
    },

    /**
     * Relay action deleteRelayGroup.
     * @param {string} uid the caller's Firebase uid
     * @param {object} data the call's data
     * @return {Promise<object>} the answer
     */
    async deleteRelayGroup(uid, data) {
      signedIn(uid);
      const groupId = checkId(data.groupId, "groupId");
      const group = await memberGroup(groupId, uid);
      if (group.ownerUid !== uid) throw new RelayError("permission-denied", "owner only");
      await removeGroup(groupId, uid);
      return {ok: true};
    },

    /**
     * The delayed task at the end of a window: one more wake-up if a call came in it.
     * @param {object} payload the task's data
     * @return {Promise<object>} the answer
     */
    async trailingSend(payload) {
      const kind = payload && payload.kind === "account" ? "account" : "group";
      const id = checkId(payload && payload.id, "id");
      if (kind === "group" && !(await store.getGroup(id))) return {sent: 0}; // deleted meanwhile
      let skip = "";
      const decision = await store.updateLimit(kind, id, (state) => {
        if (!state.pending) return {state: {...state, taskQueued: false}, action: "none"};
        skip = state.pendingSkip || "";
        return {state: {...state, pending: false, pendingSkip: "", taskQueued: false, lastSent: now()}, action: "send"};
      });
      if (decision.action !== "send") return {sent: 0};
      return {sent: await deliver(kind, id, skip)};
    },

    /**
     * Firebase Auth account deleted. Arthur's rule (2026-12-11), the same as iCloud groups: a group
     * this uid OWNS is deleted (members are woken, then every entry goes). In a group it only
     * joined, the uid and its devices leave. Its own-account devices go.
     * @param {string} uid the deleted Firebase uid
     * @return {Promise<void>}
     */
    async accountDeleted(uid) {
      for (const groupId of await store.groupsOfUid(uid)) {
        const group = await store.getGroup(groupId);
        if (!group) continue;
        if (group.ownerUid === uid) await removeGroup(groupId, uid);
        else await dropMember(groupId, uid);
      }
      await store.deleteAccount(uid);
    },
  };
}

module.exports = {makeRelay, RelayError, WINDOW_MS, sha256, joinSecretFor, tokenHash};
