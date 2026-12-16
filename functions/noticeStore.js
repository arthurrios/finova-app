/**
 * Firestore storage of the group notices (shape in notice.js). Admin SDK only: firestore.rules
 * close every collection that is not named there, so no app can read `noticeGroups`.
 */

"use strict";

/**
 * @param {object} db the admin Firestore
 * @return {object} the store notice.js expects
 */
function noticeStore(db) {
  const groups = db.collection("noticeGroups");
  return {
    async get(id) {
      const doc = await groups.doc(id).get();
      return doc.exists ? doc.data() : null;
    },
    /**
     * Makes the group doc only if it is not there.
     * @param {string} id group
     * @param {object} data the fields
     * @return {Promise<boolean>} true when made now, false when it was there
     */
    async create(id, data) {
      try {
        await groups.doc(id).create(data);
        return true;
      } catch (error) {
        if (error && (error.code === 6 || error.code === "already-exists")) return false;
        throw error;
      }
    },
    async update(id, fields) {
      await groups.doc(id).update(fields);
    },
    async remove(id) {
      await groups.doc(id).delete();
    },
    /**
     * Reads and writes the window fields in one transaction.
     * @param {string} id group
     * @param {Function} decide (state) -> {state, allowed}
     * @return {Promise<boolean>} allowed
     */
    async countInWindow(id, decide) {
      const ref = groups.doc(id);
      return db.runTransaction(async (tx) => {
        const doc = await tx.get(ref);
        const data = doc.exists ? doc.data() : {};
        const decision = decide({windowStart: data.windowStart || 0, windowCount: data.windowCount || 0});
        tx.set(ref, decision.state, {merge: true});
        return decision.allowed;
      });
    },
  };
}

module.exports = {noticeStore};
