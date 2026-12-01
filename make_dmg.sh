#!/bin/bash
# Packages MacCharge into a drag-to-Applications .dmg.
#
# If a "Developer ID Application" certificate is in the keychain the app is
# signed with it and notarized + stapled — recipients then just drag and run.
# Notarization goes one of two ways:
#   • a notarytool keychain profile, if one exists (the app and the dmg are both
#     notarized). One-time setup, run it yourself (it asks for credentials):
#       xcrun notarytool store-credentials maccharge-notary \
#         --apple-id you@example.com --team-id 7797UMZFQR
#     Override the profile name with NOTARY_PROFILE=... if you use another one.
#   • otherwise the Apple ID signed into Xcode (Settings ▸ Accounts), the way
#     YuhClear uploads: the app is wrapped in an .xcarchive and handed to
#     `xcodebuild -exportArchive`, so no app-specific password is needed. Only
#     the app is notarized this way; it carries its ticket inside the dmg.
# NOTARIZE=0 skips notarization altogether.
set -e
cd "$(dirname "$0")"

APP="MacCharge.app"
# macOS 12 edition: main's version plus a fourth number for changes made
# only on this branch (1.3.1.1, 1.3.1.2, …).
VERSION="1.3.1"
NOTARY_PROFILE="${NOTARY_PROFILE:-maccharge-notary}"
TEAM_ID="7797UMZFQR"   # URANI SOFTWARE SOLUTIONS COMPANY LIMITED

# Notarizes $APP through the Apple ID signed into Xcode and swaps in the stapled
# copy Apple sends back. Returns non-zero (leaving $APP as it was) on failure.
notarize_with_xcode() {
  local work archive bundle_id
  work="$(mktemp -d)"
  archive="$work/MacCharge.xcarchive"
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
  mkdir -p "$archive/Products/Applications"
  ditto "$APP" "$archive/Products/Applications/$APP"
  cat > "$archive/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>ApplicationProperties</key>
  <dict>
    <key>ApplicationPath</key><string>Applications/$APP</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>SigningIdentity</key><string>$SIGNER</string>
    <key>Team</key><string>$TEAM_ID</string>
  </dict>
  <key>ArchiveVersion</key><integer>2</integer>
  <key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
  <key>Name</key><string>MacCharge</string>
  <key>SchemeName</key><string>MacCharge</string>
</dict>
</plist>
PLIST
  cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
</dict>
</plist>
PLIST
  echo "  Uploading to Apple with the Xcode account…"
  if ! xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$work/ExportOptions.plist" \
         -exportPath "$work/upload" -allowProvisioningUpdates >"$work/upload.log" 2>&1; then
    tail -20 "$work/upload.log"; rm -rf "$work"; return 1
  fi
  echo "  Uploaded — waiting for Apple (usually a few minutes)…"
  local i
  for i in $(seq 1 60); do
    if xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$work/notarized" \
         >"$work/fetch.log" 2>&1; then
      rm -rf "$APP"
      ditto "$work/notarized/$APP" "$APP"
      rm -rf "$work"
      return 0
    fi
    sleep 30
  done
  echo "  Apple has not finished after 30 minutes:"; tail -5 "$work/fetch.log"
  rm -rf "$work"; return 1
}

echo "▸ Building universal app first…"
./build_app.sh            # default = universal (Intel + Apple Silicon)

# What did build_app.sh actually sign with?
SIGNER="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)/\1/p' | head -1)"
NOTARIZED=0

if [ "${NOTARIZE:-1}" = "0" ]; then
  echo "▸ NOTARIZE=0 — skipping notarization."
elif [ -n "$SIGNER" ] && xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "▸ Notarizing the app (profile: $NOTARY_PROFILE)…"
  mkdir -p dist
  NZIP="dist/MacCharge-$VERSION-notarize.zip"
  rm -f "$NZIP"
  ditto -c -k --keepParent "$APP" "$NZIP"
  xcrun notarytool submit "$NZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$NZIP"
  NOTARIZED=1
  echo "✓ App notarized and stapled"
elif [ -n "$SIGNER" ]; then
  echo "▸ Notarizing the app with the Xcode account…"
  if notarize_with_xcode; then
    xcrun stapler validate "$APP"
    NOTARIZED=1
    echo "✓ App notarized and stapled"
  else
    echo "▸ Notarization through Xcode failed — the dmg will hold a signed, un-notarized app."
  fi
else
  echo "▸ Ad-hoc signed only — skipping notarization."
fi

STAGING="$(mktemp -d)"
ditto "$APP" "$STAGING/$APP"   # ditto preserves the Spotlight-keyword xattrs
ln -s /Applications "$STAGING/Applications"

# Short install note for recipients.
if [ "$NOTARIZED" = "1" ]; then
cat > "$STAGING/README - How to open.txt" <<'TXT'
INSTALLING MacCharge
=====================
1. Drag "MacCharge" into the Applications folder (the icon next to it).
2. Open it from Launchpad or Applications. That is all — the app is signed and
   notarized by Apple, so no security warning appears.
TXT
else
cat > "$STAGING/README - How to open.txt" <<'TXT'
INSTALLING MacCharge
=====================
1. Drag "MacCharge" into the Applications folder (the icon next to it).
2. On first launch macOS may say the developer cannot be verified:
   . Open  System Settings > Privacy & Security
   . Scroll down and click "Open Anyway" on the MacCharge line.
   Or run this single command in Terminal:
       xattr -dr com.apple.quarantine "/Applications/MacCharge.app"
3. That is it. It opens normally from then on.
TXT
fi

mkdir -p dist
# This branch builds the macOS 12 edition; main builds the macOS 14+ one.
DMG="dist/MacCharge-$VERSION-macOS12.dmg"
rm -f "$DMG"
echo "▸ Creating $DMG…"
# The installer window — background picture, the app on the left, Applications
# on the right, big icons — is laid out by dmgbuild, which writes the Finder
# view settings itself (no Finder scripting). It lives in a private venv.
VENV=".build/dmgvenv"
if [ ! -x "$VENV/bin/dmgbuild" ]; then
  echo "▸ Setting up dmgbuild in $VENV…"
  python3 -m venv "$VENV" && "$VENV/bin/pip" install -q dmgbuild
fi
BG_DIR="$(mktemp -d)"
python3 make_dmg_background.py "$BG_DIR" >/dev/null
# One TIFF holding the 1x and 2x pictures, so Retina screens get the sharp one.
tiffutil -cathidpicheck "$BG_DIR/dmg-background.png" "$BG_DIR/dmg-background@2x.png" \
    -out "$BG_DIR/dmg-background.tiff" 2>/dev/null
rm "$STAGING/Applications"   # dmgbuild adds its own link
"$VENV/bin/dmgbuild" -s dmg_settings.py \
    -D staging="$STAGING" -D background="$BG_DIR/dmg-background.tiff" \
    "MacCharge" "$DMG" >/dev/null
rm -rf "$STAGING" "$BG_DIR"

# Sign + notarize the disk image itself so the download is trusted too.
if [ -n "$SIGNER" ]; then
  echo "▸ Signing the dmg…"
  codesign --force --timestamp --sign "$SIGNER" "$DMG"
fi
if [ "$NOTARIZED" = "1" ] && xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "▸ Notarizing the dmg…"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -vv "$DMG" || true
fi

echo "✓ Done → $(pwd)/$DMG  ($(du -h "$DMG" | cut -f1))"
