/**
 * Private web test of Nituva. Its own codebase ("web") and its own hosting site, so a deploy from
 * webapp/ never touches the public website or the other functions. See webapp/README.md.
 */

"use strict";

const path = require("path");
const {initializeApp} = require("firebase-admin/app");
const {getAuth} = require("firebase-admin/auth");
const {getFirestore} = require("firebase-admin/firestore");
const {onRequest} = require("firebase-functions/v2/https");
const {createGate, loadFiles} = require("./gate");
const {createConnect, fromSecretManager} = require("./connect");

initializeApp();

/**
 * The list: Firestore `webTesters/{email in lower case}`, edited by hand in the Firebase console.
 * `features` (array of text, optional) turns unfinished parts on for that person only.
 * firestore.rules has no rule for it, so no app and no browser can read it.
 * @param {string} email lower case
 * @return {Promise<{features: string[]}|null>} null = not on the list
 */
async function tester(email) {
  if (!email || email.includes("/")) return null;
  const doc = await getFirestore().collection("webTesters").doc(email).get();
  if (!doc.exists) return null;
  const features = doc.get("features");
  return {features: Array.isArray(features) ? features.filter((f) => typeof f === "string") : []};
}

let gate;
exports.nituvaWebTest = onRequest({region: "us-central1", maxInstances: 2, memory: "256MiB"}, (req, res) => {
  gate = gate || createGate({
    auth: getAuth(), tester, files: loadFiles(path.join(__dirname, "app")),
    connect: createConnect({settings: fromSecretManager(process.env.GCLOUD_PROJECT || "mybudget-9ac94")}),
    secure: process.env.FUNCTIONS_EMULATOR !== "true",
  });
  return gate(req, res);
});
