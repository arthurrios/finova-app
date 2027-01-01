#!/usr/bin/env bash
# One-time setup of the Approve button: a push to the branch "web-test" waits in Google Cloud Build
# until Arthur approves it, then deploy.sh puts it on the private test site.
# First connect the GitHub repo (README.md). Run as the project's owner. Safe to run again.
# Undo:  bash webapp/approve.sh off
set -euo pipefail

P=mybudget-9ac94
NAME=nituva-web-test
BOT=nituva-web-deploy@$P.iam.gserviceaccount.com
ROLE=nituvaWebDeploy
say() { printf '\n== %s\n' "$*"; }
g() { gcloud "$@" --project "$P" --quiet; }
# A new account takes a few seconds to exist everywhere.
again() { for _ in 1 2 3 4 5; do "$@" >/dev/null && return; sleep 5; done; echo "This did not work: $*"; exit 1; }

me=$(gcloud config get-value account 2>/dev/null)
[[ $me == *@* ]] || { echo "Cloud Shell is not signed in."; exit 1; }
number=$(gcloud projects describe "$P" --format='value(projectNumber)')

if [[ ${1:-} == off ]]; then
  g builds triggers delete "$NAME" || true
  for r in roles/cloudfunctions.developer roles/firebasehosting.admin roles/logging.logWriter "projects/$P/roles/$ROLE"; do
    g projects remove-iam-policy-binding "$P" --member "serviceAccount:$BOT" --role "$r" --condition=None >/dev/null || true
  done
  g iam service-accounts delete "$BOT" || true
  echo "The Approve button is off. The test site stays as it is."
  exit
fi

cat <<T

This makes a deploy account, $BOT. It can:
  - change, add and delete this project's server functions
  - change every Firebase website of this project, nituva.com too
  - see and turn on Google services in this project
  - write its own log
  - start server code as the project's normal server accounts
So approved code can do what those accounts can, which can include the app's server data.
It only runs for the branch "web-test", and only after you tap Approve.
You get the "Cloud Build Approver" role.
T
read -r -p "Type yes to turn this on: " ok
[[ $ok == yes ]] || { echo "Nothing was changed."; exit 1; }

say "Google services"
g services enable cloudbuild.googleapis.com iam.googleapis.com

say "Deploy account"
g iam service-accounts describe "$BOT" >/dev/null 2>&1 || g iam service-accounts create "${BOT%%@*}" --display-name "Nituva web test deploy"
can=serviceusage.services.get,serviceusage.services.list,serviceusage.services.use,serviceusage.services.enable
if g iam roles describe "$ROLE" >/dev/null 2>&1; then g iam roles update "$ROLE" --permissions "$can" >/dev/null
else g iam roles create "$ROLE" --title "Nituva web deploy: Google services" --permissions "$can" >/dev/null; fi
for r in roles/cloudfunctions.developer roles/firebasehosting.admin roles/logging.logWriter "projects/$P/roles/$ROLE"; do
  again g projects add-iam-policy-binding "$P" --member "serviceAccount:$BOT" --role "$r" --condition=None
done
for a in "$number-compute@developer.gserviceaccount.com" "$P@appspot.gserviceaccount.com"; do
  g iam service-accounts describe "$a" >/dev/null 2>&1 || continue
  again g iam service-accounts add-iam-policy-binding "$a" --member "serviceAccount:$BOT" --role roles/iam.serviceAccountUser
done

say "Approve button"
again g projects add-iam-policy-binding "$P" --member "user:$me" --role roles/cloudbuild.builds.approver --condition=None
if ! g builds triggers describe "$NAME" >/dev/null 2>&1; then
  g builds triggers create github --name "$NAME" --description "Private web test, waits for Approve" \
    --repo-owner arthurrios --repo-name finova-app --branch-pattern '^web-test$' --build-config webapp/cloudbuild.yaml \
    --service-account "projects/$P/serviceAccounts/$BOT" --require-approval ||
    { echo "Could not make the button. Is the GitHub repo connected? https://console.cloud.google.com/cloud-build/repositories?project=$P"; exit 1; }
fi
[[ $(g builds triggers describe "$NAME" --format='value(approvalConfig.approvalRequired)') == True ]] ||
  { g builds triggers delete "$NAME"; echo "Google did not turn on the approval, so I removed the button."; exit 1; }

say "DONE. Tell Claude, and the first version will wait for you here"
echo "https://console.cloud.google.com/cloud-build/builds?project=$P"
