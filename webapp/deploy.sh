#!/usr/bin/env bash
# Tests this version and puts it on the private test site. Cloud Build runs it (cloudbuild.yaml).
# It names only the web test: its own function codebase and its own hosting site.
set -euo pipefail
cd "$(dirname "$0")"

P=mybudget-9ac94
SITE=https://nituva-web-test.web.app
say() { printf '\n== %s\n' "$*"; }
fb() { npx --yes firebase-tools@16.0.1 "$@" --project "$P" --non-interactive; }
page() { curl -sSL --max-time 30 "$1" | sha256sum | cut -c1-16; }

say "Checking that only the test site is named"
node -e '
  const {hosting: h, functions: f} = require("./firebase.json");
  const ok = h.site === "nituva-web-test" && !h.target && f.length === 1 && f[0].codebase === "web" && f[0].source === "server";
  if (!ok) { console.error("firebase.json names something else. Nothing was deployed."); process.exit(1); }'
before=$(page https://nituva.com/)

say "Installing"
npm --prefix client ci --no-audit --no-fund --loglevel=error
npm --prefix server ci --no-audit --no-fund --loglevel=error

# firebase.json runs the tests and the build before each part. A failed test stops here.
say "Function"
out=$(mktemp)
if ! fb deploy --only functions:web 2>&1 | tee "$out"; then
  # The tool also ends with an error when only its clean-up rule for old build images is missing.
  grep -q "Functions successfully deployed but could not set up cleanup policy" "$out" || exit 1
fi

say "Pages"
fb deploy --only hosting

say "Checks"
for _ in 1 2 3 4 5 6; do
  [[ $(page "$SITE/login") == "$(sha256sum <public/login.html | cut -c1-16)" ]] && new=yes && break; sleep 5
done
[[ ${new:-} == yes ]] || { echo "The sign-in page is not the new one."; exit 1; }
locked=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$SITE/")
[[ $locked == "302 $SITE/login" ]] || { echo "The app is not locked as expected: $locked"; exit 1; }
# The app's own rules must arrive. Hosting's rules would block Google Drive without a word.
rules=$(curl -s -D- -o /dev/null "$SITE/" | grep -i "^content-security-policy:")
[[ $rules == *apis.google.com* ]] && { echo "The hosting rules cover the app pages."; exit 1; }
[[ $(page https://nituva.com/) == "$before" ]] && echo "nituva.com: unchanged" || echo "nituva.com: the page reads differently, tell Claude"
say "ONLINE: $SITE"
