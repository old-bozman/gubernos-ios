#!/bin/bash
# Web bundle + Xcode project. Then open Gubernos.xcodeproj, pick your iPhone and press Run (⌘R).
#   ./scripts/build.sh            bundle + project
#   ./scripts/build.sh sim        … and build + run in the iPhone simulator
#   ./scripts/build.sh device     … and build + install on the iPhone connected by cable (or on the same Wi-Fi, once paired)
#   ./scripts/build.sh archive    … and a Release archive (.build/Gubernos.xcarchive), App Store signed — a dry run
#   ./scripts/build.sh testflight … and upload that archive to App Store Connect → TestFlight (needs the app record there);
#                                 runs scripts/sim-test.sh first and stops if it fails
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
cd "$HERE"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# the signing team: $DEVELOPMENT_TEAM, else the first team signed in to Xcode (the paid one: App Groups, 1-year profiles)
export DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | grep -m1 -oE 'teamID = [A-Z0-9]+' | cut -d' ' -f3 || true)}"
# …else the team of the last device build's profile (Xcode signed out: the 1-year profiles are still on disk)
[[ -n "$DEVELOPMENT_TEAM" ]] || export DEVELOPMENT_TEAM="$(security cms -D -i .build/dd/Build/Products/Debug-iphoneos/Gubernos.app/embedded.mobileprovision 2>/dev/null | plutil -extract TeamIdentifier.0 raw -o - - 2>/dev/null || true)"
[[ -n "$DEVELOPMENT_TEAM" ]] || echo "note: no Apple ID in Xcode yet (Xcode → Settings → Accounts) — fine for the simulator"
command -v xcodegen >/dev/null || { echo "installing XcodeGen (brew)…"; brew install xcodegen; }
# Apple Health for habits (HealthKit in the signing profile, issued once by Xcode — see project.yml); GUBERNOS_HEALTHKIT=false
# builds without it (a new Apple ID / team: until Xcode has issued its profile with HealthKit)
export GUBERNOS_HEALTHKIT="${GUBERNOS_HEALTHKIT:-true}"
# Share → Gubernos (share.yml): its signing profile needs an Apple ID in Xcode the first time; until then device builds go
# without it. The simulator always has it.
xcode_account="$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | grep -c teamID || true)"
share_profile="$(grep -l 'app.gubernos.share' ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/* ~/Library/MobileDevice/Provisioning\ Profiles/* 2>/dev/null | head -1 || true)"
if [[ -z "${GUBERNOS_SHARE:-}" ]]; then
  if [[ "${1:-}" != device || "$xcode_account" != 0 || -n "$share_profile" ]]; then GUBERNOS_SHARE=true
  else GUBERNOS_SHARE=false; echo "note: Share → Gubernos left out — sign in to Xcode (Settings → Accounts) once to add it"; fi
fi
export GUBERNOS_SHARE
# TestFlight ships what's released: the web app from the checkout of gubernos main, not whatever is on dev
if [[ "${1:-}" == testflight && -e "$HOME/gubernos-live/.git" ]]; then export GUBERNOS_APP="$HOME/gubernos-live" GUBERNOS_DIR="$HOME/gubernos-live"; fi
./scripts/build-web.sh
./scripts/make-icon.sh
xcodegen generate --quiet
echo "✓ Gubernos.xcodeproj ready"
if [[ "${1:-}" == sim ]]; then
  dev=$(xcrun simctl list devices available | grep -m1 -oE 'iPhone [0-9]+[^(]*\(([0-9A-F-]{36})\)' | grep -oE '[0-9A-F-]{36}')
  xcodebuild -project Gubernos.xcodeproj -scheme Gubernos -destination "id=$dev" -derivedDataPath .build/dd build -quiet
  xcrun simctl boot "$dev" 2>/dev/null || true
  open -a Simulator 2>/dev/null || true   # not every Xcode ships the Simulator app; the device boots anyway
  xcrun simctl install "$dev" .build/dd/Build/Products/Debug-iphonesimulator/Gubernos.app
  xcrun simctl launch "$dev" app.gubernos
fi
if [[ "${1:-}" == device ]]; then
  # the first physical iPhone/iPad (its UDID looks like 00008140-001A2B3C4D5E6F7A)
  phone=$(xcrun devicectl list devices 2>/dev/null | grep -E 'iPhone|iPad' | grep physical | grep -vE 'unavailable' | grep -m1 -oE '[0-9A-F]{8}-[0-9A-F]{16}' || true)
  [[ -n "$phone" ]] || { echo "no iPhone found — connect it by cable, unlock it and tap Trust"; exit 1; }
  xcodebuild -project Gubernos.xcodeproj -scheme Gubernos -destination "id=$phone" -derivedDataPath .build/dd -allowProvisioningUpdates build -quiet
  xcrun devicectl device install app --device "$phone" .build/dd/Build/Products/Debug-iphoneos/Gubernos.app
  xcrun devicectl device process launch --device "$phone" app.gubernos || echo "installed — if it doesn't open: iPhone Settings → General → VPN & Device Management → trust the developer"
  # the watch app (GubernosWatch, inside the iPhone app) straight onto the paired watch, when Xcode sees it (Developer Mode on;
  # the first time Xcode itself has to register it: open Gubernos.xcodeproj, scheme GubernosWatch, the watch, ⌘R)
  watch=$(xcrun devicectl list devices 2>/dev/null | grep -i 'watch' | grep -E 'connected|available' | grep -vE 'simulated|unavailable' | grep -m1 -oE '[0-9A-F]{8}-[0-9A-F]{16}' || true)
  if [[ -n "$watch" ]]; then
    xcodebuild -project Gubernos.xcodeproj -scheme GubernosWatch -destination "id=$watch" -destination-timeout 60 -derivedDataPath .build/dd -allowProvisioningUpdates build -quiet \
      && xcrun devicectl device install app --device "$watch" .build/dd/Build/Products/Debug-watchos/GubernosWatch.app \
      || echo "the watch app wasn't installed (watch locked or away?) — it still comes with the iPhone app: Watch app on the iPhone → Gubernos → Install"
  fi
fi
# App Store / TestFlight: a Release archive of every target (app, widget, share, watch, watch widget), the build number
# from the clock (each upload needs a new one), then exported with the App Store profiles — `testflight` uploads it
# (the app record must exist: App Store Connect → My Apps → + New App, app.gubernos). Xcode's account signs (cloud
# distribution signing needs the Account Holder: the team key, App Manager, may not); with the App Store Connect API key
# (~/.config/gubernos/asc.json) altool uploads the exported .ipa, else Xcode's account uploads too.
if [[ "${1:-}" == archive || "${1:-}" == testflight ]]; then
  # people get what goes up: the simulator check first (fresh install, pairing, the offline copy, the outbox)
  if [[ "$1" == testflight ]]; then ./scripts/sim-test.sh || { echo "✗ not uploaded: scripts/sim-test.sh failed"; exit 1; }; fi
  build="$(date +%Y%m%d%H%M)"
  kid=""
  if [[ -f ~/.config/gubernos/asc.json ]]; then # the team key (scripts/asc.mjs uses it too)
    read -r kid iss < <(node -e 'const c=require(process.env.HOME+"/.config/gubernos/asc.json");console.log(c.keyId,c.issuerId)')
  fi
  rm -rf .build/Gubernos.xcarchive .build/export
  xcodebuild -project Gubernos.xcodeproj -scheme Gubernos -configuration Release -destination 'generic/platform=iOS' \
    -archivePath .build/Gubernos.xcarchive -derivedDataPath .build/dd-release -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$build" archive -quiet
  dest=export; [[ "$1" == testflight && -z "$kid" ]] && dest=upload
  cat > .build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$dest</string>
  <key>teamID</key><string>$DEVELOPMENT_TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><false/>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath .build/Gubernos.xcarchive -exportOptionsPlist .build/ExportOptions.plist \
    -exportPath .build/export -allowProvisioningUpdates
  if [[ "$1" == testflight && -n "$kid" ]]; then
    xcrun altool --upload-app -f .build/export/Gubernos.ipa -t ios --apiKey "$kid" --apiIssuer "$iss" --output-format normal
  fi
  if [[ "$1" == testflight ]]; then echo "✓ build $build uploaded — App Store Connect processes it (~10–30 min), then it shows in TestFlight"
  else echo "✓ build $build archived and exported: .build/export (not uploaded; ./scripts/build.sh testflight uploads)"; fi
fi
