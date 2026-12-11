#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h}"
APP_NAME="NetPulse"
VERSION="1.0.0"
DIST_DIR="${PROJECT_DIR}/dist"
STAGING_DIR="${DIST_DIR}/dmg_staging"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"

cd "${PROJECT_DIR}"
mkdir -p "${DIST_DIR}"

echo "[1/5] Building release binary (attempting Universal arm64 + x86_64)..."
ARCH_TAG="universal"
BIN_PATH=""

if swift build -c release --arch arm64 --arch x86_64 2>&1; then
    BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
    echo "Universal (arm64 + x86_64) build succeeded!"
else
    echo "Universal x86_64 SDK target unavailable on this macOS SDK; building Apple Silicon (arm64) release..."
    ARCH_TAG="arm64"
    swift build -c release --arch arm64
    BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}"
fi

if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: Binary not found at ${BIN_PATH}"
    exit 1
fi

echo "Binary architectures:"
file "${BIN_PATH}"

echo "[2/5] Generating AppIcon.icns..."
ICONSET_DIR="/tmp/NetPulseReleaseIcon.iconset"
ICNS_FILE="${DIST_DIR}/AppIcon.icns"
swift "${PROJECT_DIR}/scripts/generate_icon.swift" "${ICONSET_DIR}"
iconutil -c icns "${ICONSET_DIR}" -o "${ICNS_FILE}"
rm -rf "${ICONSET_DIR}"

echo "[3/5] Assembling ${APP_NAME}.app bundle..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${ICNS_FILE}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.NetPulse</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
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

codesign --force --deep --sign - "${APP_BUNDLE}"

echo "[4/5] Packaging DMG installer..."
DMG_NAME="${APP_NAME}-v${VERSION}-${ARCH_TAG}.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
ZIP_NAME="${APP_NAME}-v${VERSION}-${ARCH_TAG}.zip"
ZIP_PATH="${DIST_DIR}/${ZIP_NAME}"

rm -rf "${STAGING_DIR}" "${DMG_PATH}" "${ZIP_PATH}"
mkdir -p "${STAGING_DIR}"
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

cat > "${STAGING_DIR}/首次打开说明.txt" <<'README'
NetPulse — macOS 原生网络综合诊断工具（支持绕过 VPN TUN）
========================================================

【安装方式】
将 NetPulse.app 拖入旁边的 Applications（应用程序）文件夹即可。

【系统要求】
macOS 14.0 (Sonoma) 及以上版本。

【首次打开提示“无法验证开发者”或“已损坏”的处理方式】
本软件为免费自制工具，未经过苹果付费开发者公证（$99/年）。
通过微信 / 飞书 / 浏览器传输到其他 Mac 后，系统会自动加上隔离标记，任选以下一种方式放行即可：

方式一（推荐，一条命令）：
1. 先将 NetPulse.app 拖到「应用程序」文件夹
2. 打开「终端」，执行：
   xattr -cr /Applications/NetPulse.app
3. 重新双击打开即可正常使用。

方式二（图形界面）：
1. 双击 NetPulse.app，若弹出拦截提示点「完成」或「好」
2. 打开「系统设置」→「隐私与安全性」→ 向下滚动找到 NetPulse → 点击「仍要打开」并输入密码确认。

【主要功能】
- 持续监控（TCPing / ICMP Ping）：多目标并发、实时延迟曲线、异常过滤、导出 CSV/Markdown
- 绕过 VPN TUN 开关（快捷键 ⌘⇧B）：内核级 IP_BOUND_IF 强绑物理网卡 + 直连 DNS，跳过 Clash/VPN TUN 与 Fake-IP
- 端口批量扫描（单机多端口 & CIDR 网段）
- 路由追踪 & 持续 MTR 模式
- DNS 多源对比 & Fake-IP 识别
- HTTP(S) 分段耗时瀑布图 & TLS 证书有效期检测
- 本机网卡 / 路由表 / 监听端口 / DNS 与代理 / ARP 邻居表
- IPv4 子网 CIDR 计算器 & 运维端口速查
README

hdiutil create \
    -volname "${APP_NAME} ${VERSION}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"

rm -rf "${STAGING_DIR}"

echo "[5/5] Packaging ZIP archive..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

echo "=== RELEASE ARTIFACTS READY ==="
ls -lh "${DMG_PATH}" "${ZIP_PATH}"
