/**
 * Firestore storage of the wake-up relay (the shape is described in relay.js). Admin SDK only:
 * firestore.rules close these collections to every app.
 */

"use strict";

/**
 * @param {object} db the admin Firestore
 * @return {object} the store relay.js expects
 */
function firestoreStore(db) {
  const groups = db.collection("relayGroups");
  const accounts = db.collection("relayAccounts");

  /**
   * @param {object} query a query or collection
   * @return {Promise<Array<object>>} device docs with their hash
   */
  async function devices(query) {
    const snap = await query.get();
    return snap.docs.map((doc) => ({hash: doc.id, ...doc.data()}));
  }

  /**
   * Deletes every doc of a query, in batches of 400.
   * @param {object} query a query or collection
   * @return {Promise<void>}
   */
  async function deleteAll(query) {
    const snap = await query.get();
    for (let i = 0; i < snap.docs.length; i += 400) {
      const batch = db.batch();
      for (const doc of snap.docs.slice(i, i + 400)) batch.delete(doc.ref);
      await batch.commit();
    }
  }

  return {
    async getGroup(id) {
      const doc = await groups.doc(id).get();
      return doc.exists ? doc.data() : null;
    },
    async putGroup(id, data) {
      await groups.doc(id).set(data);
    },
    async deleteGroup(id) {
      await deleteAll(groups.doc(id).collection("devices"));
      await groups.doc(id).delete();
    },
    async groupsOfUid(uid) {
      const snap = await groups.where("members", "array-contains", uid).get();
      return snap.docs.map((doc) => doc.id);
    },
    listGroupDevices: (id) => devices(groups.doc(id).collection("devices")),
    async putGroupDevice(id, hash, data) {
      await groups.doc(id).collection("devices").doc(hash).set(data);
    },
    async deleteGroupDevice(id, hash) {
      await groups.doc(id).collection("devices").doc(hash).delete();
    },
    async deleteGroupDevicesOfUid(id, uid) {
      await deleteAll(groups.doc(id).collection("devices").where("uid", "==", uid));
    },
    listAccountDevices: (uid) => devices(accounts.doc(uid).collection("devices")),
    async putAccountDevice(uid, hash, data) {
      await accounts.doc(uid).collection("devices").doc(hash).set(data);
    },
    async deleteAccountDevice(uid, hash) {
      await accounts.doc(uid).collection("devices").doc(hash).delete();
    },
    async deleteAccount(uid) {
      await deleteAll(accounts.doc(uid).collection("devices"));
      await accounts.doc(uid).delete();
    },
    /**
     * Reads and writes the rate-limit fields in one transaction.
     * @param {string} kind group or account
     * @param {string} id group id or uid
     * @param {Function} decide (state) -> {state, action, delay}
     * @return {Promise<object>} the decision
     */
    async updateLimit(kind, id, decide) {
      const ref = (kind === "group" ? groups : accounts).doc(id);
      return db.runTransaction(async (tx) => {
        const doc = await tx.get(ref);
        const data = doc.exists ? doc.data() : {};
        const state = {
          lastSent: data.lastSent || 0, pending: !!data.pending,
          pendingSkip: data.pendingSkip || "", taskQueued: !!data.taskQueued,
        };
        const decision = decide(state);
        const s = decision.state;
        tx.set(ref, {lastSent: s.lastSent, pending: s.pending, pendingSkip: s.pendingSkip, taskQueued: s.taskQueued},
          {merge: true});
        return decision;
      });
    },
  };
}

module.exports = {firestoreStore};
