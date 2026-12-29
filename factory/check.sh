#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/magnesium-check.XXXXXXXX")
device=
# Called by the EXIT trap, including when a test fails.
# shellcheck disable=SC2329
cleanup() {
	cd "$root"
	if [[ -n "$device" ]]; then
		xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
		xcrun simctl delete "$device" || echo "Failed to remove temporary simulator $device" >&2
	fi
	rm -rf "$work"
}
trap 'cleanup' EXIT

# Copy the working sources, including uncommitted changes, without local signing or build data.
mkdir "$work/config"
cp project.yml Magnesium.xctestplan .swift-format .swiftlint.yml "$work/"
cp config/{Debug,Release,Magnesium,Magnesium-Debug,Magnesium-Release}.xcconfig config/Package.resolved "$work/config/"
rsync -r --exclude .build --exclude .swiftpm --exclude '.env*' Sources Tests Packages "$work/"
cd "$work"
xcrun swift-format lint --recursive Sources Tests Packages/*/Sources Packages/*/Tests
swiftlint lint --strict --no-cache

# Disable telemetry only in the throwaway copy. Stop if the startup code changes.
app=Sources/Magnesium/MagnesiumApp.swift
sed -i '' 's|options\.dsn = "https://.*"|options.enabled = false|' "$app"
if ! grep -q 'options\.enabled = false' "$app" || grep -q 'options\.dsn' "$app"; then
	echo "Could not disable Sentry in the temporary app. Check MagnesiumApp.swift." >&2
	exit 1
fi
echo 'PRODUCT_BUNDLE_IDENTIFIER = dev.magnesium.factory' > config/Signing.xcconfig
xcodegen generate --spec project.yml

xcrun swiftc "$root/factory/onboarding.swift" -o "$work/check-onboarding"
device=$(xcrun simctl create "Magnesium check $$" "iPhone 17")
build=(
	-project Magnesium.xcodeproj -scheme Magnesium -testPlan Magnesium
	-onlyUsePackageVersionsFromResolvedFile
	-destination "platform=iOS Simulator,id=$device" -derivedDataPath "$work/DerivedData"
	-jobs 4 -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
	COMPILER_INDEX_STORE_ENABLE=NO
)
xcodebuild build-for-testing "${build[@]}"

xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" DerivedData/Build/Products/Debug-iphonesimulator/Magnesium.app
xcrun simctl launch --terminate-running-process "$device" dev.magnesium.factory
deadline=$((SECONDS + 120))
while true; do
	sleep 2
	xcrun simctl io "$device" screenshot onboarding.png
	if "$work/check-onboarding" onboarding.png; then
		echo "Onboarding offers only Add Deluge Server"
		break
	fi
	if (( SECONDS >= deadline )); then
		echo "Expected the first-client prompt and Add Deluge Server without qBittorrent" >&2
		exit 1
	fi
done
xcrun simctl terminate "$device" dev.magnesium.factory
xcodebuild test-without-building "${build[@]}"
echo "Magnesium checks passed"
