#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h}"
APP_NAME="NetPulse"
INSTALL_PATH="/Applications/${APP_NAME}.app"
LOCAL_DIST_APP="${PROJECT_DIR}/dist/${APP_NAME}.app"

cd "${PROJECT_DIR}"

echo "[1/4] Building release binary..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: Binary not found at ${BIN_PATH}"
    exit 1
fi

echo "[2/4] Generating macOS AppIcon.icns..."
ICONSET_DIR="/tmp/NetPulseAppIcon.iconset"
ICNS_FILE="${PROJECT_DIR}/dist/AppIcon.icns"
mkdir -p "${PROJECT_DIR}/dist"
swift "${PROJECT_DIR}/scripts/generate_icon.swift" "${ICONSET_DIR}"
iconutil -c icns "${ICONSET_DIR}" -o "${ICNS_FILE}"
rm -rf "${ICONSET_DIR}"

echo "[3/4] Assembling ${APP_NAME}.app bundle..."
rm -rf "${LOCAL_DIST_APP}"
mkdir -p "${LOCAL_DIST_APP}/Contents/MacOS"
mkdir -p "${LOCAL_DIST_APP}/Contents/Resources"

cp "${BIN_PATH}" "${LOCAL_DIST_APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${LOCAL_DIST_APP}/Contents/MacOS/${APP_NAME}"
cp "${ICNS_FILE}" "${LOCAL_DIST_APP}/Contents/Resources/AppIcon.icns"

cat > "${LOCAL_DIST_APP}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>NetPulse</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.NetPulse</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>NetPulse</string>
    <key>CFBundleDisplayName</key>
    <string>NetPulse</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "[4/4] Ad-hoc codesigning & installing to ${INSTALL_PATH}..."
codesign --force --deep --sign - "${LOCAL_DIST_APP}"
rm -rf "${INSTALL_PATH}"
cp -R "${LOCAL_DIST_APP}" "${INSTALL_PATH}"
codesign --force --deep --sign - "${INSTALL_PATH}"

echo "DONE! Installed at: ${INSTALL_PATH}"
ls -la "${INSTALL_PATH}/Contents/MacOS/${APP_NAME}"
