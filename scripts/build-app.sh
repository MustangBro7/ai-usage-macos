#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"

swift run AIUsageChecks
products_dir="$project_dir/.build/apple/Products/Release"
if ! swift build -c release --arch arm64 --arch x86_64; then
  echo "Multi-architecture SwiftPM build unavailable; building and merging architecture slices"
  swift build -c release --arch arm64
  swift build -c release --arch x86_64
  mkdir -p "$products_dir"
  lipo -create \
    "$project_dir/.build/arm64-apple-macosx/release/AIUsage" \
    "$project_dir/.build/x86_64-apple-macosx/release/AIUsage" \
    -output "$products_dir/AIUsage"
  /usr/bin/ditto \
    "$project_dir/.build/arm64-apple-macosx/release/AIUsage_AIUsage.bundle" \
    "$products_dir/AIUsage_AIUsage.bundle"
fi

app_dir="$project_dir/build/AI Usage.app"
contents_dir="$app_dir/Contents"
mkdir -p "$contents_dir/MacOS" "$contents_dir/Resources"
cp "$products_dir/AIUsage" "$contents_dir/MacOS/AIUsage"
resource_bundle="$products_dir/AIUsage_AIUsage.bundle"
if [[ -d "$resource_bundle" ]]; then
  /usr/bin/ditto "$resource_bundle" "$contents_dir/Resources/AIUsage_AIUsage.bundle"
fi

cat > "$contents_dir/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.abhinav.aiusage</string>
  <key>CFBundleName</key><string>AI Usage</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleExecutable</key><string>AIUsage</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Abhinav Mohan</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$app_dir"
