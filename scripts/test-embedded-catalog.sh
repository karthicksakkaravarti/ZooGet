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
entry=catalog-native.tsx
mode=()
if [[ "${2:-}" == "--home" ]]; then
  entry=catalog-home.tsx
  mode=(--home)
  export EXPO_UNSTABLE_TREE_SHAKING=1 EXPO_UNSTABLE_METRO_OPTIMIZE_GRAPH=1
elif [[ -n "${2:-}" ]]; then
  echo 'Expected a simulator UDID and optional --home' >&2
  exit 1
fi
export CI=1 EXPO_OFFLINE=1 EXPO_NO_DOTENV=1 EXPO_NO_TELEMETRY=1
(
  cd apps/mobile
  corepack pnpm exec expo export:embed --platform ios --entry-file "$entry" --dev false \
    --max-workers 2 --bundle-output "$work/main.jsbundle" --assets-dest "$work"
)
python3 scripts/prepare-catalog-pilot.py "$work" "${mode[@]}"
args=()
if [[ -n "${ZOOGET_SWIFT_PACKAGES:-}" ]]; then
  args+=(-clonedSourcePackagesDirPath "$ZOOGET_SWIFT_PACKAGES" -disableAutomaticPackageResolution -skipPackageUpdates)
fi
xcodebuild -project "$work/ZooGet.xcodeproj" -scheme ZooGet -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$work/DerivedData" \
  "${args[@]}" -parallel-testing-enabled NO -jobs 3 COMPILER_INDEX_STORE_ENABLE=NO ONLY_ACTIVE_ARCH=YES \
  -resultBundlePath "$work/Embedded.xcresult" test
