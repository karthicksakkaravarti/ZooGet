#!/bin/bash
# Build a disposable simulator variant of the existing SwiftUI customer target.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
device="${1:?Pass a booted iOS simulator UDID}"
xcrun simctl list devices available | grep -F "($device) (Booted)" > /dev/null || {
  echo 'A booted iOS Simulator is required.' >&2
  exit 1
}
work=$(mktemp -d "${TMPDIR:-/tmp}/ZooGetCatalog.XXXXXXXX")
echo "Catalog simulator project and results in $work"
export CI=1 EXPO_OFFLINE=1 EXPO_NO_DOTENV=1 EXPO_NO_TELEMETRY=1
(
  cd apps/mobile
  corepack pnpm exec expo export:embed --platform ios --entry-file catalog-native.tsx --dev false \
    --max-workers 2 --bundle-output "$work/main.jsbundle" --assets-dest "$work"
)
python3 scripts/prepare-catalog-pilot.py "$work"
args=()
if [[ -n "${ZOOGET_SWIFT_PACKAGES:-}" ]]; then
  args+=(-clonedSourcePackagesDirPath "$ZOOGET_SWIFT_PACKAGES" -disableAutomaticPackageResolution -skipPackageUpdates)
fi
xcodebuild -project "$work/ZooGet.xcodeproj" -scheme ZooGet -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$work/DerivedData" \
  "${args[@]}" -parallel-testing-enabled NO -jobs 3 COMPILER_INDEX_STORE_ENABLE=NO ONLY_ACTIVE_ARCH=YES \
  -resultBundlePath "$work/Embedded.xcresult" test
