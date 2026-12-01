#!/usr/bin/env bash
# Usage: scripts/build-ipa.sh p1   -> build/p1/Milo-p1-unsigned.ipa
set -euo pipefail
cd "$(dirname "$0")/.."
PHASE="${1:-dev}"; OUT="build/${PHASE}"
# p14 -> version 0.14.0 (build 14), so Settings and SideStore show which build is installed.
VERSION_ARGS=()
if [[ "$PHASE" =~ ^p([0-9]+)$ ]]; then N="${BASH_REMATCH[1]}"; VERSION_ARGS=(MARKETING_VERSION="0.${N}.0" CURRENT_PROJECT_VERSION="${N}"); fi
SIM="${SIM:-platform=iOS Simulator,name=iPhone 17 Pro Max}"   # override with SIM=... if not installed
[ -f Milo.xcodeproj/project.pbxproj ] || xcodegen generate
rm -rf "$OUT"; mkdir -p "$OUT"
xcodebuild -version > "$OUT/toolchain.txt"
xcodebuild test -project Milo.xcodeproj -scheme Milo -skipMacroValidation -skipPackagePluginValidation -derivedDataPath build/dd -destination "$SIM" -quiet
xcodebuild archive -project Milo.xcodeproj -scheme Milo -skipMacroValidation -skipPackagePluginValidation -derivedDataPath build/dd -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$OUT/Milo.xcarchive" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" ${VERSION_ARGS[@]+"${VERSION_ARGS[@]}"} -quiet
mkdir -p "$OUT/Payload"
cp -R "$OUT/Milo.xcarchive/Products/Applications/Milo.app" "$OUT/Payload/"
# Keep the dSYMs for crash reports; drop the rest of the archive to save disk space.
mv "$OUT/Milo.xcarchive/dSYMs" "$OUT/dSYMs" 2>/dev/null || true
rm -rf "$OUT/Milo.xcarchive"
# Ad-hoc sign extensions first (each with its own entitlements), then the app with the sideload entitlements
# (increased memory limit, App Group). SideStore re-signs everything with your Apple ID and keeps them.
for APPEX in "$OUT"/Payload/Milo.app/PlugIns/*.appex; do
  [ -d "$APPEX" ] || continue
  NAME=$(basename "$APPEX" .appex)
  codesign --force --sign - --entitlements "$NAME/$NAME.entitlements" "$APPEX"
done
if [ -f Milo/Milo-sideload.entitlements ]; then
  codesign --force --sign - --entitlements Milo/Milo-sideload.entitlements "$OUT/Payload/Milo.app"
fi
# Build record: exact package versions, alongside toolchain.txt and SHA256SUMS.
RESOLVED=Milo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
[ -f "$RESOLVED" ] && cp "$RESOLVED" "$OUT/Package.resolved"
( cd "$OUT" && zip -qry "Milo-${PHASE}-unsigned.ipa" Payload )
shasum -a 256 "$OUT/Milo-${PHASE}-unsigned.ipa" | tee "$OUT/SHA256SUMS"
echo "Done: $OUT/Milo-${PHASE}-unsigned.ipa"
