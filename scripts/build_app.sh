#!/usr/bin/env bash
# Builds "WeChat for Agent.app" (menu-bar host + wechat-ctx CLI + 4 Share Extensions).
#
# Layout:
#   WeChat for Agent.app/Contents/
#     MacOS/WeChatForAgent            host app (unsandboxed, Resources/WeChatForAgent.entitlements)
#     MacOS/wechat-ctx                CLI
#     PlugIns/<Appex>.appex/          one per ShareSlotAction, all from the single
#                                     WeChatForAgentShare binary (sandboxed, no network)
#
# Public builds MUST use ad-hoc signing (default SIGN_IDENTITY="-").
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP_NAME="WeChat for Agent"
EXECUTABLE_NAME="WeChatForAgent"
CLI_NAME="wechat-ctx"
SHARE_EXECUTABLE="WeChatForAgentShare"
BUNDLE_ID="${WECHAT_FOR_AGENT_BUNDLE_ID:-app.rawcontext.wechat-for-agent}"
VERSION="${WECHAT_FOR_AGENT_VERSION:-0.6.5}"
BUILD_NUM="${WECHAT_FOR_AGENT_BUILD:-605}"
ENABLE_OPEN_WITH_LINK_RECEIVER="${WECHAT_FOR_AGENT_OPEN_WITH_RECEIVER:-1}"
OUT_DIR="${WECHAT_FOR_AGENT_OUT_DIR:-${REPO_ROOT}/dist}"
RES_SRC="${REPO_ROOT}/Resources"
SHARE_INFO_TEMPLATE="${RES_SRC}/Share-Info.plist"
SHARE_ENTITLEMENTS="${RES_SRC}/WeChatForAgentShare.entitlements"
APP_ENTITLEMENTS="${RES_SRC}/WeChatForAgent.entitlements"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
MAKE_DMG=0
INSTALL_LOCAL=0

# Share slots — keep in sync with ShareSlotAction.shippedSlots (Sources/WeChatShareKit/ShareInbox.swift).
# Single clean, untruncated entry in WeChat's 「其他应用」 menu.
# Format: rawValue|bundleSuffix|appexName|displayName
SHARE_SLOTS=(
  "copy_to_codex|ShareCopyCodex|WeChatForAgentShareCopyCodex|复制给 Agent"
)
RETIRED_SHARE_SUFFIXES=(
  "ShareCollectBatch"
  "ShareSendCodex"
  "ShareArchiveOnly"
)

log() { echo "[WeChat for Agent] $*"; }
die() { echo "[WeChat for Agent] ERROR: $*" >&2; exit 1; }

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

for f in "${SHARE_INFO_TEMPLATE}" "${SHARE_ENTITLEMENTS}" "${APP_ENTITLEMENTS}"; do
  [[ -f "${f}" ]] || die "missing resource: ${f}"
done

log "Building release binaries (${EXECUTABLE_NAME} + ${CLI_NAME} + ${SHARE_EXECUTABLE}) v${VERSION} (${BUILD_NUM})..."
(cd "${REPO_ROOT}" && swift build -c release)
BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release --show-bin-path)"

for exe in "${EXECUTABLE_NAME}" "${CLI_NAME}" "${SHARE_EXECUTABLE}"; do
  [[ -x "${BIN_DIR}/${exe}" ]] || die "executable not found at ${BIN_DIR}/${exe}"
done

APP_BUNDLE="${OUT_DIR}/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RES_DIR="${CONTENTS}/Resources"
PLUGINS_DIR="${CONTENTS}/PlugIns"

# Drop any previous dist bundle from LaunchServices before replacing it.
if [[ -d "${APP_BUNDLE}" && -x "${LSREGISTER}" ]]; then
  "${LSREGISTER}" -u "${APP_BUNDLE}" >/dev/null 2>&1 || true
fi
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RES_DIR}" "${PLUGINS_DIR}"
for exe in "${EXECUTABLE_NAME}" "${CLI_NAME}"; do
  cp "${BIN_DIR}/${exe}" "${MACOS_DIR}/${exe}"
  chmod 755 "${MACOS_DIR}/${exe}"
done

# Generate AppIcon.icns cleanly if missing or script is available
ICON_PNG="${REPO_ROOT}/assets/AppIcon-1024.png"
if [[ ! -f "${ICON_PNG}" && -f "${SCRIPT_DIR}/generate_icon.swift" ]]; then
  log "Generating AppIcon..."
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
if [[ "${ENABLE_OPEN_WITH_LINK_RECEIVER}" == "1" ]]; then
  plutil -insert CFBundleURLTypes -xml "<array><dict><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>Alternate</string><key>CFBundleURLName</key><string>${BUNDLE_ID}.link-receiver</string><key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array></dict></array>" "${CONTENTS}/Info.plist"
fi
plutil -lint "${CONTENTS}/Info.plist" >/dev/null

# Assemble one .appex per share slot from the single WeChatForAgentShare binary.
APPEX_BUNDLES=()
APPEX_IDS=()
for slot in "${SHARE_SLOTS[@]}"; do
  IFS='|' read -r action suffix appex_name display_name <<<"${slot}"
  appex="${PLUGINS_DIR}/${appex_name}.appex"
  ext_id="${BUNDLE_ID}.${suffix}"
  mkdir -p "${appex}/Contents/MacOS" "${appex}/Contents/Resources"
  cp "${BIN_DIR}/${SHARE_EXECUTABLE}" "${appex}/Contents/MacOS/${appex_name}"
  chmod 755 "${appex}/Contents/MacOS/${appex_name}"

  plist="${appex}/Contents/Info.plist"
  cp "${SHARE_INFO_TEMPLATE}" "${plist}"
  plutil -replace CFBundleExecutable -string "${appex_name}" "${plist}"
  plutil -replace CFBundleIdentifier -string "${ext_id}" "${plist}"
  plutil -replace CFBundleDisplayName -string "${display_name}" "${plist}"
  plutil -replace CFBundleName -string "${display_name}" "${plist}"
  plutil -replace CFBundleShortVersionString -string "${VERSION}" "${plist}"
  plutil -replace CFBundleVersion -string "${BUILD_NUM}" "${plist}"
  plutil -replace RCShareAction -string "${action}" "${plist}"
  plutil -lint "${plist}" >/dev/null

  if [[ -f "${RES_DIR}/AppIcon.icns" ]]; then
    cp "${RES_DIR}/AppIcon.icns" "${appex}/Contents/Resources/AppIcon.icns"
  fi
  APPEX_BUNDLES+=("${appex}")
  APPEX_IDS+=("${ext_id}")
  log "Assembled ${appex_name}.appex (${ext_id}, action=${action})"
done

# Code signing, inside-out. Default to clean ad-hoc "-" (never hardcode personal identities).
IDENTITY="${SIGN_IDENTITY:--}"
log "Signing (inside-out) with identity: ${IDENTITY}"
SIGN_FLAGS=(--force --sign "${IDENTITY}")
if [[ "${IDENTITY}" != "-" ]]; then
  SIGN_FLAGS+=(--options runtime --timestamp)
fi

for appex in "${APPEX_BUNDLES[@]}"; do
  codesign "${SIGN_FLAGS[@]}" --entitlements "${SHARE_ENTITLEMENTS}" "${appex}"
done
codesign "${SIGN_FLAGS[@]}" --identifier "${BUNDLE_ID}.${CLI_NAME}" "${MACOS_DIR}/${CLI_NAME}"
codesign "${SIGN_FLAGS[@]}" --entitlements "${APP_ENTITLEMENTS}" "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

# The dist copy must never be registered, or the Share menu shows duplicate entries.
if [[ -x "${LSREGISTER}" ]]; then
  "${LSREGISTER}" -u "${APP_BUNDLE}" >/dev/null 2>&1 || true
fi
if command -v pluginkit >/dev/null 2>&1; then
  for appex in "${APPEX_BUNDLES[@]}"; do
    pluginkit -r "${appex}" >/dev/null 2>&1 || true
  done
fi

log "Built: ${APP_BUNDLE}"

if [[ "${MAKE_DMG}" -eq 1 ]]; then
  DMG_PATH="${OUT_DIR}/WeChat-for-Agent-v${VERSION}.dmg"
  STAGING="$(mktemp -d)"
  ditto "${APP_BUNDLE}" "${STAGING}/${APP_NAME}.app"
  ln -s /Applications "${STAGING}/Applications"
  rm -f "${DMG_PATH}"
  hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING}" -ov -format UDZO "${DMG_PATH}" >/dev/null
  rm -rf "${STAGING}"
  if [[ "${IDENTITY}" != "-" ]]; then
    codesign --force --sign "${IDENTITY}" --timestamp "${DMG_PATH}"
    codesign --verify --strict "${DMG_PATH}"
  fi
  log "Created DMG: ${DMG_PATH}"
fi

if [[ "${INSTALL_LOCAL}" -eq 1 ]]; then
  INSTALLED_APP="${HOME}/Applications/${APP_NAME}.app"
  CLI_LINK_DIR="${HOME}/.local/bin"
  CLI_LINK="${CLI_LINK_DIR}/${CLI_NAME}"
  CLI_TARGET="${INSTALLED_APP}/Contents/MacOS/${CLI_NAME}"
  SHARE_INBOX="${HOME}/Library/Application Support/WeChatForAgent/ShareInbox"

  mkdir -p "${HOME}/Applications"
  if [[ -d "${INSTALLED_APP}" && -x "${LSREGISTER}" ]]; then
    "${LSREGISTER}" -u "${INSTALLED_APP}" >/dev/null 2>&1 || true
  fi
  rm -rf "${INSTALLED_APP}"
  ditto "${APP_BUNDLE}" "${INSTALLED_APP}"

  # Pre-create the shared inbox so the sandboxed extension never needs to create
  # directories above ShareInbox/ (outside its temporary-exception path).
  mkdir -p "${SHARE_INBOX}/Staging" "${SHARE_INBOX}/Ready" "${SHARE_INBOX}/Processed"
  chmod 700 "${SHARE_INBOX}" "${SHARE_INBOX}/Staging" "${SHARE_INBOX}/Ready" "${SHARE_INBOX}/Processed"

  if [[ -x "${LSREGISTER}" ]]; then
    "${LSREGISTER}" -f "${INSTALLED_APP}" || log "WARN: lsregister -f failed (non-fatal)"
  fi

  # Unregister any retired v0.4 extra share slots so WeChat's Share menu stays 100% clean.
  if command -v pluginkit >/dev/null 2>&1; then
    for retired in "${RETIRED_SHARE_SUFFIXES[@]}"; do
      pluginkit -e ignore -i "${BUNDLE_ID}.${retired}" >/dev/null 2>&1 || true
    done
    for i in "${!APPEX_IDS[@]}"; do
      ext_id="${APPEX_IDS[$i]}"
      appex_path="${INSTALLED_APP}/Contents/PlugIns/$(basename "${APPEX_BUNDLES[$i]}")"
      pluginkit -a "${appex_path}" >/dev/null 2>&1 || log "WARN: pluginkit -a failed for ${ext_id} (non-fatal)"
      pluginkit -e use -i "${ext_id}" >/dev/null 2>&1 || log "WARN: pluginkit -e use failed for ${ext_id} (non-fatal)"
    done
    log "Share Extension registration status:"
    for ext_id in "${APPEX_IDS[@]}"; do
      status_line="$(pluginkit -m -A -v -i "${ext_id}" 2>/dev/null | head -n 1 || true)"
      if [[ -n "${status_line}" ]]; then
        echo "    ${status_line}"
      else
        echo "    ?  ${ext_id} (not yet visible to pluginkit; launch the app once, then check System Settings > Extensions > Sharing)"
      fi
    done
  else
    log "WARN: pluginkit not found; enable extensions in System Settings > General > Login Items & Extensions > Sharing"
  fi

  # Atomic symlink update: create a temp link next to the target, then rename over it.
  mkdir -p "${CLI_LINK_DIR}"
  TMP_LINK="${CLI_LINK_DIR}/.${CLI_NAME}.tmp.$$"
  ln -sfn "${CLI_TARGET}" "${TMP_LINK}"
  mv -f "${TMP_LINK}" "${CLI_LINK}"

  log "Installed app: ${INSTALLED_APP}"
  log "Installed CLI: ${CLI_LINK} -> ${CLI_TARGET}"
  case ":${PATH}:" in
    *":${CLI_LINK_DIR}:"*) ;;
    *) log "NOTE: add ${CLI_LINK_DIR} to PATH to run '${CLI_NAME}' directly." ;;
  esac
  log "Try: ${CLI_NAME} status"
fi
