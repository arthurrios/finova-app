#!/usr/bin/env bash
# One-time setup that lets the web stay connected to Google Drive for weeks (server/connect.js).
# It keeps the Google client's secret and a new random lock in Google Secret Manager, and lets only the web
# test's own server account read them. Nothing is written in the repo or on the screen. Safe to run again.
# Undo:  bash webapp/stay-connected.sh off
set -euo pipefail

P=mybudget-9ac94
NAME=nituva-web-drive
# Both addresses open the same site, and Google must know each one.
BACKS=(https://app.nituva.com/api/drive/back https://nituva-web-test.web.app/api/drive/back)
g() { gcloud "$@" --project "$P" --quiet; }

me=$(gcloud config get-value account 2>/dev/null)
[[ $me == *@* ]] || { echo "Cloud Shell is not signed in."; exit 1; }

if [[ ${1:-} == off ]]; then
  g secrets delete "$NAME"
  echo "Done. The web asks for Google again every hour."
  exit
fi

cat <<T

First make the Google client, on this page (it opens in another tab):
  https://console.cloud.google.com/auth/clients/create?project=$P
    Application type:          Web application
    Name:                      Nituva web
    Authorized redirect URIs:  ${BACKS[0]}
                               ${BACKS[1]}   (tap Add URI for the second)
Tap Create. Google shows a Client ID and a Client secret. Paste them here, only here, never in a chat.

T
read -r -p "Client ID: " id
[[ $id =~ ^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$ ]] || { echo "This is not a client ID. Nothing was changed."; exit 1; }
read -r -s -p "Client secret (it stays hidden): " secret; echo
[[ $secret =~ ^[A-Za-z0-9_-]{20,}$ ]] || { echo "This is not a client secret. Nothing was changed."; exit 1; }

# Google answers "invalid_grant" to a made-up code when the ID and the secret belong together.
for BACK in "${BACKS[@]}"; do
  answer=$(printf 'grant_type=authorization_code&code=x&client_id=%s&client_secret=%s&redirect_uri=%s' "$id" "$secret" "$BACK" |
    curl -sS https://oauth2.googleapis.com/token --data-binary @-)
  case $answer in
    *invalid_client*) echo "Google does not know this ID with this secret. Nothing was changed."; exit 1 ;;
    *redirect_uri_mismatch*) echo "The redirect address is missing in the client: $BACK. Nothing was changed."; exit 1 ;;
  esac
done

number=$(gcloud projects describe "$P" --format='value(projectNumber)')
server=$(g functions describe nituvaWebTest --region us-central1 --format='value(serviceConfig.serviceAccountEmail)' 2>/dev/null || true)
server=${server:-$number-compute@developer.gserviceaccount.com}

g services enable secretmanager.googleapis.com
g secrets describe "$NAME" >/dev/null 2>&1 || g secrets create "$NAME" --replication-policy automatic
# A new lock would end every connection, so one that is there stays.
lock=$(g secrets versions access latest --secret "$NAME" 2>/dev/null | sed -n 's/.*"lock":"\([^"]*\)".*/\1/p' || true)
lock=${lock:-$(openssl rand -base64 32)}
printf '{"id":"%s","secret":"%s","lock":"%s"}' "$id" "$secret" "$lock" | g secrets versions add "$NAME" --data-file=- >/dev/null
for _ in 1 2 3 4 5; do
  g secrets add-iam-policy-binding "$NAME" --member "serviceAccount:$server" --role roles/secretmanager.secretAccessor >/dev/null && ok=1 && break
  sleep 5
done
[[ ${ok:-} ]] || { echo "Google did not give the server access. Run this again in a minute."; exit 1; }

echo
echo "== DONE. Tell Claude. The web can stay connected a minute after the new version is online."
echo "Check once that this page says \"In production\", or Google ends each connection after 7 days:"
echo "https://console.cloud.google.com/auth/audience?project=$P"
