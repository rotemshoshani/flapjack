#!/bin/zsh
# Builds Flapjack.app next to this script.
#
# Signing: by default the app is signed "ad hoc", with no developer certificate. macOS would then
# treat every rebuild as a new app and ask for Accessibility again, so the signature states that
# any build with Flapjack's identifier counts as Flapjack. The catch: another program on this Mac could
# claim the same identifier. To close that, sign with a certificate of your own:
#   FLAPJACK_SIGN_ID="My Certificate" ./build.sh
set -e
cd "${0:h}"
id=local.flapjack.windowmanager
swift build -c release --product Flapjack
app=Flapjack.app
rm -rf $app
mkdir -p $app/Contents/MacOS
cp .build/release/Flapjack $app/Contents/MacOS/Flapjack
cat > $app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleName</key><string>Flapjack</string>
  <key>CFBundleExecutable</key><string>Flapjack</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
P
if [[ -n $FLAPJACK_SIGN_ID ]]; then
  codesign --force --sign "$FLAPJACK_SIGN_ID" $app
else
  codesign --force --sign - --requirements "=designated => identifier \"$id\"" $app
fi
echo "Built $PWD/$app"
