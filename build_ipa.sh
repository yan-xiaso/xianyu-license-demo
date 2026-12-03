#!/usr/bin/env bash
# Build an UNSIGNED LicenseDemo.ipa on macOS.
# Unsigned IPA is for TrollStore / re-signing with AltStore, Sideloadly, eSign, etc.
# For a normal signed IPA use Xcode: Product > Archive > Distribute App.
set -euo pipefail

cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen not found. Install with: brew install xcodegen" >&2
  exit 1
fi

xcodegen generate
rm -rf build out LicenseDemo-unsigned.ipa

xcodebuild \
  -project LicenseDemo.xcodeproj \
  -scheme LicenseDemo \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO

APP="build/Build/Products/Release-iphoneos/LicenseDemo.app"
if [[ ! -d "$APP" ]]; then
  echo "app not found at $APP" >&2
  exit 1
fi

mkdir -p out/Payload
cp -R "$APP" out/Payload/
(cd out && zip -qr ../LicenseDemo-unsigned.ipa Payload)

echo "built: $(pwd)/LicenseDemo-unsigned.ipa"
echo "install with TrollStore, or re-sign with your certificate."
