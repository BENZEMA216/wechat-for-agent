#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP_NAME="WeChat for Agent"
EXECUTABLE_NAME="WeChatForAgent"
CLI_NAME="wechat-ctx"
BUNDLE_ID="${WECHAT_FOR_AGENT_BUNDLE_ID:-app.rawcontext.wechat-for-agent}"
VERSION="${WECHAT_FOR_AGENT_VERSION:-0.3.0}"
BUILD_NUM="${WECHAT_FOR_AGENT_BUILD:-300}"
OUT_DIR="${WECHAT_FOR_AGENT_OUT_DIR:-${REPO_ROOT}/dist}"
MAKE_DMG=0
INSTALL_LOCAL=0

for arg in "$@"; do
  case "$arg" in
    --dmg) MAKE_DMG=1 ;;
    --install) INSTALL_LOCAL=1 ;;
    --out-dir=*) OUT_DIR="${arg#*=}" ;;
    -h|--help)
      echo "Usage: SIGN_IDENTITY=\"-\" $0 [--install] [--dmg] [--out-dir=<dir>]"
      exit 0
      ;;
    *)
      echo "[WeChat for Agent] ERROR: unknown argument: ${arg}" >&2
      exit 2
      ;;
  esac
done

echo "[WeChat for Agent] Building release binaries (${EXECUTABLE_NAME} + ${CLI_NAME}) v${VERSION}..."
(cd "${REPO_ROOT}" && swift build -c release)
BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release --show-bin-path)"

for exe in "${EXECUTABLE_NAME}" "${CLI_NAME}"; do
  if [[ ! -x "${BIN_DIR}/${exe}" ]]; then
    echo "[WeChat for Agent] ERROR: executable not found at ${BIN_DIR}/${exe}" >&2
    exit 1
  fi
done

APP_BUNDLE="${OUT_DIR}/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RES_DIR="${CONTENTS}/Resources"

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RES_DIR}"
for exe in "${EXECUTABLE_NAME}" "${CLI_NAME}"; do
  cp "${BIN_DIR}/${exe}" "${MACOS_DIR}/${exe}"
  chmod 755 "${MACOS_DIR}/${exe}"
done

# Generate AppIcon.icns cleanly if missing or script is available
ICON_PNG="${REPO_ROOT}/assets/AppIcon-1024.png"
if [[ ! -f "${ICON_PNG}" && -f "${SCRIPT_DIR}/generate_icon.swift" ]]; then
  echo "[WeChat for Agent] Generating AppIcon..."
  swift "${SCRIPT_DIR}/generate_icon.swift" "${ICON_PNG}"
fi
if [[ -f "${ICON_PNG}" ]]; then
  ICONSET_PARENT="$(mktemp -d)"
  ICONSET_TMP="${ICONSET_PARENT}/AppIcon.iconset"
  mkdir -p "${ICONSET_TMP}"
  for sz in 16 32 128 256 512; do
    sips -z "${sz}" "${sz}" "${ICON_PNG}" --out "${ICONSET_TMP}/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "${sz2}" "${sz2}" "${ICON_PNG}" --out "${ICONSET_TMP}/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "${ICONSET_TMP}" -o "${RES_DIR}/AppIcon.icns"
  rm -rf "${ICONSET_PARENT}"
fi

cat > "${CONTENTS}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${EXECUTABLE_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUM}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
  <key>NSScreenCaptureUsageDescription</key>
  <string>WeChat for Agent 仅在微信处于前台且您主动抓取或开启收录时，使用系统 ScreenCaptureKit 与 Apple Vision 纯内存识别可见聊天文字并本地归档至 ~/RawContext/WeChat，绝不落盘截图、绝不上传云端。</string>
</dict>
</plist>
EOF

# Code signing: default to clean ad-hoc "-" for public builds (never hardcode personal signing identities)
IDENTITY="${SIGN_IDENTITY:--}"
echo "[WeChat for Agent] Signing app bundle with identity: ${IDENTITY}"
if [[ "${IDENTITY}" == "-" ]]; then
  codesign --force --deep --sign - "${APP_BUNDLE}"
else
  codesign --force --deep --options runtime --sign "${IDENTITY}" "${APP_BUNDLE}"
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "[WeChat for Agent] Built: ${APP_BUNDLE}"

if [[ "${MAKE_DMG}" -eq 1 ]]; then
  DMG_PATH="${OUT_DIR}/WeChat-for-Agent-v${VERSION}.dmg"
  STAGING="$(mktemp -d)"
  cp -R "${APP_BUNDLE}" "${STAGING}/"
  ln -s /Applications "${STAGING}/Applications"
  rm -f "${DMG_PATH}"
  hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING}" -ov -format UDZO "${DMG_PATH}" >/dev/null
  rm -rf "${STAGING}"
  echo "[WeChat for Agent] Created DMG: ${DMG_PATH}"
fi

if [[ "${INSTALL_LOCAL}" -eq 1 ]]; then
  INSTALLED_APP="${HOME}/Applications/${APP_NAME}.app"
  CLI_LINK_DIR="${HOME}/.local/bin"
  CLI_LINK="${CLI_LINK_DIR}/${CLI_NAME}"
  CLI_TARGET="${INSTALLED_APP}/Contents/MacOS/${CLI_NAME}"

  mkdir -p "${HOME}/Applications"
  rm -rf "${INSTALLED_APP}"
  cp -R "${APP_BUNDLE}" "${INSTALLED_APP}"

  # Atomic symlink update: create a temp link next to the target, then rename over it.
  mkdir -p "${CLI_LINK_DIR}"
  TMP_LINK="${CLI_LINK_DIR}/.${CLI_NAME}.tmp.$$"
  ln -sfn "${CLI_TARGET}" "${TMP_LINK}"
  mv -f "${TMP_LINK}" "${CLI_LINK}"

  echo "[WeChat for Agent] Installed app: ${INSTALLED_APP}"
  echo "[WeChat for Agent] Installed CLI: ${CLI_LINK} -> ${CLI_TARGET}"
  case ":${PATH}:" in
    *":${CLI_LINK_DIR}:"*) ;;
    *) echo "[WeChat for Agent] NOTE: add ${CLI_LINK_DIR} to PATH to run '${CLI_NAME}' directly." ;;
  esac
  echo "[WeChat for Agent] Try: ${CLI_NAME} status"
fi
