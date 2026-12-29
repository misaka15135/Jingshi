#!/bin/bash
# Run from the unpacked project on the user's M-series Mac.
set -eu
set -o pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"
MODE="${1:-check}"
SDK_VERSION=3.50.4
SDK_SHA=1a2b7f8d79929ac65234d9e779f88be6f7ef94b1244abd694637c371ed72f8ed
CACHE="$HOME/Library/Caches/JingshiBuild"
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 FLUTTER_SUPPRESS_ANALYTICS=true DART_SUPPRESS_ANALYTICS=true
mkdir -p "$CACHE"
fail(){ printf '\n%s\n' "$1" >&2; exit 1; }
[ "$(uname -s)" = Darwin ] || fail "请在 Mac 上运行此脚本。"
[ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] || fail "此包为 Apple 芯片的 Mac 准备。"
if [ "$(uname -m)" != arm64 ]; then
  exec /usr/bin/arch -arm64 /bin/bash "$ROOT/tool/apple.sh" "$MODE"
fi
printf '精拾  ·  本机构建\nmacOS %s   %s\n' "$(sw_vers -productVersion)" "$(uname -m)"
if [ -d /Applications/Xcode.app/Contents/Developer ] && [ -z "${DEVELOPER_DIR:-}" ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcodebuild -version; then
  fail "请安装完整版 Xcode，首次打开后完成许可及组件安装，然后再运行。"
fi
if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
  fail "请先在本机打开 Xcode，按提示完成首次初始化。"
fi
xcrun --sdk macosx --show-sdk-version || fail "Xcode 中找不到 macOS SDK。"
case "$MODE" in
  iphone) xcrun --sdk iphoneos --show-sdk-version || fail "请在 Xcode 中安装 iOS 平台组件。" ;;
  mac|check|test) ;;
  *) fail "用法  bash tool/apple.sh mac | iphone | check | test" ;;
esac
for file in macos/Runner/Info.plist macos/Runner/Release.entitlements ios/Runner/Info.plist ios/Frameworks/onnxruntime.xcframework/Info.plist; do
  /usr/bin/plutil -lint "$file"
done
[ -s assets/asr/model.int8.onnx ] || fail "没有找到离线模型。请完整解压整个文件夹。"
if [ -f ASSETS.sha256 ]; then shasum -a 256 -c ASSETS.sha256 || fail "资源校验失败，请重新传输完整压缩包。"; fi
# Ensure architecture and public ORT entry points are actually present in
# both binary distributions before starting a long Flutter download.
check_ort() {
  local file="$1"
  [ -s "$file" ] || fail "推理库缺失，请重新解压整个目录。"
  xcrun lipo "$file" -verify_arch arm64 || fail "推理库缺少 Apple 芯片版本。"
  if ! xcrun nm -arch arm64 -gU "$file" 2>/dev/null | grep -E '[[:space:]]_OrtGetApiBase$' >/dev/null; then
    echo "未能通过 nm 检查推理库导出，请在运行后确认演示报告显示术语增强。"
  fi
}
check_ort "macos/Frameworks/libonnxruntime.1.23.2.dylib"
check_ort "ios/Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/onnxruntime"
if [ "$MODE" = check ]; then
  xcrun swiftc -frontend -parse macos/Runner/MainFlutterWindow.swift macos/Runner/AppDelegate.swift
  xcrun swiftc -frontend -parse ios/Runner/SceneDelegate.swift ios/Runner/AppDelegate.swift
  echo "资源和 Swift 语法检查通过。此步骤不会安装软件。"
  exit 0
fi
FLUTTER="$CACHE/$SDK_VERSION/flutter/bin/flutter"
if [ -x "$FLUTTER" ]; then
  echo "使用已缓存的 Flutter $SDK_VERSION"
elif command -v flutter >/dev/null && flutter --version | grep -F "Flutter $SDK_VERSION " >/dev/null; then
  FLUTTER="$(command -v flutter)"
else
  echo "将下载 Flutter $SDK_VERSION 官方 Apple 芯片版到个人缓存，并校验 SHA-256。"
  echo "首次运行需联网。无需管理员权限。"
  SDK_ARCHIVE="$CACHE/flutter_macos_arm64_$SDK_VERSION-stable.zip"
  URL="https://storage.googleapis.com/flutter_infra_release/releases/stable/macos/flutter_macos_arm64_$SDK_VERSION-stable.zip"
  if [ ! -f "$SDK_ARCHIVE" ]; then
    curl --fail --location --retry 4 --connect-timeout 35 --continue-at - --output "$SDK_ARCHIVE.part" "$URL"
    mv "$SDK_ARCHIVE.part" "$SDK_ARCHIVE"
  fi
  if [ "$(shasum -a 256 "$SDK_ARCHIVE" | awk '{print $1}')" != "$SDK_SHA" ]; then
    mv "$SDK_ARCHIVE" "$SDK_ARCHIVE.invalid-$(date +%s)"
    fail "Flutter 下载校验未通过，已隔离该文件。请重新运行。"
  fi
  stage="$(mktemp -d "$CACHE/extract.XXXXXX")"
  ditto -x -k "$SDK_ARCHIVE" "$stage"
  [ -x "$stage/flutter/bin/flutter" ] || fail "Flutter 解压失败，请检查磁盘空间。"
  [ ! -e "$CACHE/$SDK_VERSION" ] || fail "缓存目录不完整，请把该版本的 Flutter 缓存移出后重试。"
  mv "$stage" "$CACHE/$SDK_VERSION"
fi
export PATH="$(dirname "$FLUTTER"):$PATH"
"$FLUTTER" --version
if [ "$MODE" = iphone ]; then "$FLUTTER" precache --ios; else "$FLUTTER" precache --macos; fi
"$FLUTTER" pub get --enforce-lockfile
case "$MODE" in
  mac)
    "$FLUTTER" build macos --release
    APP="$ROOT/build/macos/Build/Products/Release/精拾.app"
    if [ ! -d "$APP" ]; then APP="$(find "$ROOT/build/macos/Build/Products/Release" -maxdepth 1 -type d -name '*.app' -print -quit)"; fi
    [ -d "$APP" ] || fail "没有找到构建产物，请查看上方日志。"
    codesign --verify --deep "$APP"
    [ -s "$APP/Contents/Frameworks/libonnxruntime.1.23.2.dylib" ] || fail "应用包未嵌入本地推理库，请检查 Xcode 的 Embed Frameworks。"
    [ -f "$APP/Contents/Frameworks/App.framework/Resources/flutter_assets/assets/asr/model.int8.onnx" ] || fail "应用包缺少离线模型。"
    printf '构建成功。可将 “%s” 拖到应用程序文件夹。\n' "$APP"
    open -R "$APP"
    open "$APP"
    ;;
  iphone)
    "$FLUTTER" build ios --release --no-codesign
    APP="$(find "$ROOT/build/ios/iphoneos" -maxdepth 1 -type d -name '*.app' -print -quit)"
    [ -n "$APP" ] || fail "未找到 iOS 应用，请查看上方构建日志。"
    [ -n "$(find "$APP" -name model.int8.onnx -print -quit)" ] || fail "iOS 构建缺少语音模型。"
    echo "未签名构建通过。请将 iPhone 连接到 Mac，在 Xcode 的 Runner 目标选择个人 Team 和唯一 Bundle ID。"
    echo "建议为 Run 选择 Release，再选你的 iPhone 并按 ⌘R。完成后可断开电脑。"
    open "$ROOT/ios/Runner.xcworkspace"
    ;;
  test)
    "$FLUTTER" test test
    "$FLUTTER" test integration_test/device_test.dart -d macos -r expanded
    ;;
esac
