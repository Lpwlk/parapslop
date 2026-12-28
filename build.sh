#!/bin/zsh
# Builds Parapslop.app next to this script. Needs only Xcode or its command line tools.
set -e
cd "$(dirname "$0")"
APP=Parapslop.app
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
swiftc -O -j "$(sysctl -n hw.ncpu)" -swift-version 5 -enforce-exclusivity=unchecked Sources/*.swift -o $APP/Contents/MacOS/Parapslop
[[ -f AppIcon.icns ]] && cp AppIcon.icns $APP/Contents/Resources/
[[ -d Maps ]] && rsync -a --delete --delete-excluded --exclude "near*.jpg" Maps/ $APP/Contents/Resources/Maps/
cat > $APP/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Parapslop</string>
<key>CFBundleIdentifier</key><string>local.parapslop.game</string>
<key>CFBundleExecutable</key><string>Parapslop</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.games</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force -s - $APP 2>/dev/null
echo "Built $PWD/$APP"
