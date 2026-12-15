/**
 * Firebase Cloud Functions for Finova App
 *
 * This function sends push notifications to all users when a new app version
 * is released. It triggers when the 'app_config/version' document is updated
 * in Firestore.
 *
 * Usage:
 * 1. Deploy this function: firebase deploy --only functions
 * 2. When releasing a new version, update the Firestore document:
 *    - Collection: app_config
 *    - Document: version
 *    - Field: latest (string) - e.g., "1.2.1"
 */

const functions = require("firebase-functions");
const admin = require("firebase-admin");

// Initialize Firebase Admin SDK
admin.initializeApp();

/**
 * Triggered when the app version document is updated in Firestore.
 * Sends a push notification to all devices subscribed to 'app_updates' topic.
 */
exports.notifyNewVersion = functions.firestore
  .document("app_config/version")
  .onUpdate(async (change, context) => {
    const newData = change.after.data();
    const oldData = change.before.data();

    const newVersion = newData.latest;
    const oldVersion = oldData.latest;

    // Only send notification if version actually changed
    if (newVersion === oldVersion) {
      console.log("Version unchanged, skipping notification");
      return null;
    }

    console.log(`Version changed: ${oldVersion} → ${newVersion}`);

    // Construct the notification message
    const message = {
      topic: "app_updates",
      notification: {
        title: "New Update Available! 🎉",
        body: `Finova ${newVersion} is now available on the App Store. Update now for the latest features!`,
      },
      data: {
        type: "app_update",
        version: newVersion,
        oldVersion: oldVersion || "",
      },
      apns: {
        headers: {
          "apns-priority": "10",
        },
        payload: {
          aps: {
            "sound": "default",
            "badge": 1,
            "content-available": 1,
          },
        },
      },
    };

    try {
      // Send notification to all subscribers of 'app_updates' topic
      const response = await admin.messaging().send(message);
      console.log("✅ Notification sent successfully:", response);
      console.log(`   Version: ${newVersion}`);
      console.log(`   Topic: app_updates`);

      // Optionally, log to Firestore for tracking
      await admin.firestore().collection("notification_logs").add({
        type: "app_update",
        version: newVersion,
        previousVersion: oldVersion,
        sentAt: admin.firestore.FieldValue.serverTimestamp(),
        messageId: response,
        success: true,
      });

      return response;
    } catch (error) {
      console.error("❌ Error sending notification:", error);

      // Log the error
      await admin.firestore().collection("notification_logs").add({
        type: "app_update",
        version: newVersion,
        previousVersion: oldVersion,
        sentAt: admin.firestore.FieldValue.serverTimestamp(),
        success: false,
        error: error.message,
      });

      throw error;
    }
  });

/**
 * HTTP endpoint to manually trigger a version notification (for testing).
 *
 * Usage:
 * curl -X POST https://your-region-your-project.cloudfunctions.net/sendVersionNotification \
 *   -H "Content-Type: application/json" \
 *   -d '{"version": "1.2.1"}'
 */
exports.sendVersionNotification = functions.https.onRequest(async (req, res) => {
  // Only allow POST requests
  if (req.method !== "POST") {
    res.status(405).send("Method not allowed");
    return;
  }

  const {version} = req.body;

  if (!version) {
    res.status(400).send("Missing 'version' in request body");
    return;
  }

  console.log(`Manual notification triggered for version: ${version}`);

  const message = {
    topic: "app_updates",
    notification: {
      title: "New Update Available! 🎉",
      body: `Finova ${version} is now available on the App Store. Update now for the latest features!`,
    },
    data: {
      type: "app_update",
      version: version,
    },
    apns: {
      headers: {
        "apns-priority": "10",
      },
      payload: {
        aps: {
          sound: "default",
          badge: 1,
        },
      },
    },
  };

  try {
    const response = await admin.messaging().send(message);
    console.log("✅ Manual notification sent:", response);
    res.status(200).json({
      success: true,
      messageId: response,
      version: version,
    });
  } catch (error) {
    console.error("❌ Error sending manual notification:", error);
    res.status(500).json({
      success: false,
      error: error.message,
    });
  }
});

// ---------------------------------------------------------------------------------------------
// Group wake-up relay (docs/group-wakeup-relay-plan.md). Google Drive can not push to phones:
// after a phone sends changes to a Drive group (or to its personal Drive space) it calls
// `groupChanged` / `accountChanged`, and we send a data-only push to the other phones. The rules
// are in relay.js (tested with fakes in test/relay.test.js); this part only wires Firebase.
// Nothing here writes notification_logs: no logs are kept for groups.
// ---------------------------------------------------------------------------------------------

const {getFunctions} = require("firebase-admin/functions");
const {makeRelay, RelayError} = require("./relay");
const {firestoreStore} = require("./relayStore");

const TRAILING_QUEUE = "relayTrailingSend";

/**
 * Data-only, high priority. iOS: a silent push (content-available, priority 5). No text at all.
 * @param {Array<string>} tokens FCM push addresses
 * @param {object} data the wake-up ({type, g})
 * @return {Promise<Array<string>>} tokens FCM says are dead
 */
async function sendWake(tokens, data) {
  const dead = [];
  for (let i = 0; i < tokens.length; i += 500) {
    const chunk = tokens.slice(i, i + 500);
    const response = await admin.messaging().sendEachForMulticast({
      tokens: chunk,
      data,
      android: {priority: "high"},
      apns: {
        headers: {"apns-priority": "5", "apns-push-type": "background"},
        payload: {aps: {"content-available": 1}},
      },
    });
    response.responses.forEach((r, index) => {
      const code = r.error && r.error.code;
      if (code === "messaging/registration-token-not-registered" || code === "messaging/invalid-registration-token") {
        dead.push(chunk[index]);
      }
    });
  }
  return dead;
}

let relayInstance = null;

/** @return {object} the relay, made on first use */
function relay() {
  if (!relayInstance) {
    relayInstance = makeRelay({
      store: firestoreStore(admin.firestore()),
      send: sendWake,
      enqueue: (payload, delaySeconds) =>
        getFunctions().taskQueue(TRAILING_QUEUE).enqueue(payload, {scheduleDelaySeconds: delaySeconds}),
    });
  }
  return relayInstance;
}

/**
 * A callable function for one relay action: signed in, errors as HTTPS codes.
 * @param {string} name the relay action
 * @return {object} the Cloud Function
 */
function callable(name) {
  return functions.https.onCall(async (data, context) => {
    const uid = context.auth ? context.auth.uid : undefined;
    try {
      return await relay()[name](uid, data || {});
    } catch (error) {
      if (error instanceof RelayError) throw new functions.https.HttpsError(error.code, error.message);
      console.error(`relay ${name} failed`, error.message);
      throw new functions.https.HttpsError("internal", "relay failed");
    }
  });
}

exports.createRelayGroup = callable("createRelayGroup");
exports.joinRelayGroup = callable("joinRelayGroup");
exports.registerGroupDevice = callable("registerGroupDevice");
exports.registerAccountDevice = callable("registerAccountDevice");
exports.groupChanged = callable("groupChanged");
exports.accountChanged = callable("accountChanged");
exports.leaveRelayGroup = callable("leaveRelayGroup");
exports.removeRelayMember = callable("removeRelayMember");
exports.rotateJoinSecret = callable("rotateJoinSecret");
exports.deleteRelayGroup = callable("deleteRelayGroup");

// ---------------------------------------------------------------------------------------------
// Group notices, end to end encrypted (notice.js). No sign-in: App Check proves the call comes
// from the real app, and the code never reads `context.auth`, so no uid is seen. Logs: counts and
// error codes only.
// ---------------------------------------------------------------------------------------------

const {makeNotices} = require("./notice");
const {noticeStore} = require("./noticeStore");

/**
 * Sends one visible alert to each address.
 * @param {Array<string>} tokens FCM push addresses
 * @param {object} message the alert fields (notice.alertMessage)
 * @return {Promise<Array<number>>} indexes of the addresses FCM says are gone
 */
async function sendNotice(tokens, message) {
  const response = await admin.messaging().sendEachForMulticast({tokens, ...message});
  const dead = [];
  response.responses.forEach((r, index) => {
    const code = r.error && r.error.code;
    if (code === "messaging/registration-token-not-registered" || code === "messaging/invalid-registration-token") {
      dead.push(index);
    }
  });
  return dead;
}

let noticesInstance = null;

/** @return {object} the notice relay, made on first use */
function notices() {
  if (!noticesInstance) noticesInstance = makeNotices({store: noticeStore(admin.firestore()), send: sendNotice});
  return noticesInstance;
}

/**
 * A callable for one notice action: App Check required, no sign-in, nothing about the call logged.
 * @param {string} name the action
 * @return {object} the Cloud Function
 */
function noticeCallable(name) {
  return functions.runWith({enforceAppCheck: true}).https.onCall(async (data) => {
    try {
      return await notices()[name](data || {});
    } catch (error) {
      if (error instanceof RelayError) throw new functions.https.HttpsError(error.code, error.code);
      console.error(`notice ${name} failed`, error && error.code ? String(error.code) : "unknown");
      throw new functions.https.HttpsError("internal", "notice failed");
    }
  });
}

exports.registerNoticeGroup = noticeCallable("registerNoticeGroup");
exports.rotateNoticeKey = noticeCallable("rotateNoticeKey");
exports.deleteNoticeGroup = noticeCallable("deleteNoticeGroup");
exports.groupNotice = noticeCallable("groupNotice");

/** The window-end task: one more wake-up if a change came in the window. */
exports.relayTrailingSend = functions.tasks
  .taskQueue({retryConfig: {maxAttempts: 3, minBackoffSeconds: 5}, rateLimits: {maxConcurrentDispatches: 20}})
  .onDispatch(async (data) => {
    await relay().trailingSend(data);
  });

/** Account deleted: out of every relay group (ownership moves), devices gone. */
exports.relayAccountDeleted = functions.auth.user().onDelete(async (user) => {
  await relay().accountDeleted(user.uid);
});
