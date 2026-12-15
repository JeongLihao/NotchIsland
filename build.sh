#!/bin/bash
# 编译并打包成 build/浮屿.app
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/浮屿.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/NotchIsland "$APP/Contents/MacOS/"
# 读取「正在播放」的辅助库，由 /usr/bin/perl 加载
clang -dynamiclib -fobjc-arc -framework Foundation -o "$APP/Contents/Resources/NowPlaying.dylib" Helper/NowPlaying.m
cp Info.plist "$APP/Contents/"
# 图标由 Icon/make-icon.swift 生成，改设计后重新生成 Icon/AppIcon.icns
cp Icon/AppIcon.icns "$APP/Contents/Resources/"
# 有开发者证书就用它签名：辅助功能权限认的是证书，重新编译后不用再授权一次。
# 没有证书时用临时签名，能运行，但每次重新编译后要重新允许辅助功能。
if security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then
    codesign --force --sign "Apple Development" "$APP"
else
    echo "没找到「Apple Development」证书，改用临时签名（ad-hoc）"
    codesign --force --sign - "$APP"
fi

echo "已生成 $APP"

# ./build.sh --install：装到「应用程序」并重启浮屿
if [[ "${1:-}" == "--install" ]]; then
    pkill -x NotchIsland || true
    rm -rf "/Applications/浮屿.app"
    cp -R "$APP" /Applications/
    open "/Applications/浮屿.app"
    echo "已安装到 /Applications 并重新启动"
fi
