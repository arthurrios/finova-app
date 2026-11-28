#!/bin/sh
# Ads: an Xcode build phase of the Finova target ("Check AdMob ids").
# A Release build (and so every archive, in Xcode Cloud or on a Mac) must carry the real AdMob ids,
# never Google's test ids: those show "Test Ad" and earn nothing. Debug and Demo keep test ids.
# The ids are the FINOVA_ADMOB_APP_ID / FINOVA_AD_UNIT_* build settings of the Finova target.

[ "${CONFIGURATION}" = "Release" ] || exit 0

check() {
    case "$2" in
        ca-app-pub-3940256099942544*)
            echo "error: $1 is still Google's TEST AdMob id. Paste the real id in the Finova target's Release build settings."
            exit 1 ;;
        ca-app-pub-*) ;;
        *)
            echo "error: $1 is missing or not an AdMob id."
            exit 1 ;;
    esac
}

check FINOVA_ADMOB_APP_ID "${FINOVA_ADMOB_APP_ID}"
check FINOVA_AD_UNIT_DASHBOARD "${FINOVA_AD_UNIT_DASHBOARD}"
check FINOVA_AD_UNIT_SETTINGS "${FINOVA_AD_UNIT_SETTINGS}"
echo "AdMob ids: OK (real ids)"
