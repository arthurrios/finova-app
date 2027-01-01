#!/usr/bin/env bash
# Puts the private web test online. Run it in Google Cloud Shell, signed in as the project's owner.
# Safe to run again: it only adds what is missing. It never touches the public website, the other
# functions or DNS. The signed-in account goes on the list, so no e-mail address is in this file.
set -euo pipefail
cd "$(dirname "$0")"

P=mybudget-9ac94
SITE=nituva-web-test
DOMAIN=test.nituva.com
say() { printf '\n== %s\n' "$*"; }
fb() { npx --yes firebase-tools@16.0.1 "$@" --project "$P"; }
api() { # method, address, [body]
  local token; token=$(gcloud auth print-access-token)
  curl -sS --fail-with-body -X "$1" "$2" -H "x-goog-user-project: $P" -H 'content-type: application/json' ${3:+--data "$3"} \
    -H @- <<<"authorization: Bearer $token"
}
public() { curl -sSL --max-time 30 https://nituva.com/ | sha256sum | cut -c1-16; }

say "Checking your sign-in"
me=$(gcloud config get-value account 2>/dev/null | tr '[:upper:]' '[:lower:]')
[[ $me == *@* ]] || { echo "Cloud Shell is not signed in."; exit 1; }
gcloud projects describe "$P" --format='value(projectId)'
before=$(public)

say "Building and testing (about 2 minutes)"
npm --prefix client ci --no-audit --no-fund --loglevel=error
npm --prefix server ci --no-audit --no-fund --loglevel=error
npm --prefix client test
npm --prefix server test
npm --prefix client run build

say "Test site and sign-in entry"
sites=$(api GET "https://firebasehosting.googleapis.com/v1beta1/projects/$P/sites?pageSize=100")
jq -e --arg s "/$SITE" 'any(.sites[]?; .name | endswith($s))' <<<"$sites" >/dev/null || fb hosting:sites:create "$SITE"
apps=$(api GET "https://firebase.googleapis.com/v1beta1/projects/$P/webApps?pageSize=100")
jq -e '(.apps // []) | length > 0' <<<"$apps" >/dev/null || fb apps:create WEB "Nituva Web Test"

say "Allowing Google sign-in on the test address"
auth=https://identitytoolkit.googleapis.com/admin/v2/projects/$P/config
old=$(api GET "$auth" | jq -c '.authorizedDomains // []')
# An empty answer would wipe the addresses that the phone apps and the website use.
jq -e 'length > 0' <<<"$old" >/dev/null || { echo "Could not read the current sign-in addresses. Nothing was changed there."; exit 1; }
new=$(jq -c --arg a "$DOMAIN" --arg b "$SITE.web.app" '. + ([$a, $b] - .)' <<<"$old")
[[ $old == "$new" ]] || api PATCH "$auth?updateMask=authorizedDomains" "{\"authorizedDomains\":$new}" >/dev/null

say "Adding your account, and only yours, to the list"
list="https://firestore.googleapis.com/v1/projects/$P/databases/(default)/documents/webTesters"
api GET "$list/$me" >/dev/null 2>&1 || api PATCH "$list/$me?currentDocument.exists=false" '{"fields":{"features":{"arrayValue":{}}}}' >/dev/null
# Turns on "see my own data from Google Drive", for this account only.
mine=$(api GET "$list/$me" | jq -c '[.fields.features.arrayValue.values[]?.stringValue]')
if ! jq -e 'index("drive")' <<<"$mine" >/dev/null; then
  api PATCH "$list/$me?updateMask.fieldPaths=features&currentDocument.exists=true" \
    "$(jq -c '{fields:{features:{arrayValue:{values:((. + ["drive"]) | map({stringValue:.}))}}}}' <<<"$mine")" >/dev/null
fi
echo "People on the list: $(api GET "$list" | jq '(.documents // []) | length')"

say "Putting it online (about 3 minutes)"
# The function can go online and the command still end with a warning about old build images.
fb deploy --only functions:web || echo "The command above reported a problem. Checking if the function is there."
gcloud functions describe nituvaWebTest --gen2 --region us-central1 --project "$P" --format='value(state)' | grep -qx ACTIVE
fb deploy --only hosting

say "Asking for $DOMAIN"
domains=https://firebasehosting.googleapis.com/v1beta1/projects/$P/sites/$SITE/customDomains
api GET "$domains/$DOMAIN" >/dev/null 2>&1 || api POST "$domains?customDomainId=$DOMAIN" '{}' >/dev/null
for _ in 1 2 3 4 5 6; do
  dns=$(api GET "$domains/$DOMAIN" | jq -r '.requiredDnsUpdates.desired[]?.records[]? | select(.requiredAction == "ADD") | "  type: \(.type)   name: \(.domainName)   value: \(.rdata)"')
  [[ -n $dns ]] && break; sleep 5
done

say "Checks"
echo "Sign-in page: $(curl -s -o /dev/null -w '%{http_code}' "https://$SITE.web.app/login") (should be 200)"
echo "App without sign-in: $(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "https://$SITE.web.app/") (should be 302 and end in /login)"
if [[ $(public) == "$before" ]]; then echo "nituva.com: unchanged"; else echo "nituva.com: the page reads differently, tell Claude"; fi

say "DONE. Add this DNS record where nituva.com is managed"
echo "${dns:-  Google has no record to show yet. Run this again in a few minutes.}"
echo "Until then you can open https://$SITE.web.app"
