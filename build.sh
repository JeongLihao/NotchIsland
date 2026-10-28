#!/bin/bash
# 编译并打包成 build/刘海岛.app
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/刘海岛.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/NotchIsland "$APP/Contents/MacOS/"
# 读取「正在播放」的辅助库，由 /usr/bin/perl 加载
clang -dynamiclib -fobjc-arc -framework Foundation -o "$APP/Contents/Resources/NowPlaying.dylib" Helper/NowPlaying.m
cp Info.plist "$APP/Contents/"
# 图标由 Icon/make-icon.swift 生成，改设计后重新生成 Icon/AppIcon.icns
cp Icon/AppIcon.icns "$APP/Contents/Resources/"
# 用固定的开发者证书签名：辅助功能权限认的是证书，重新编译后不用再授权一次
codesign --force --sign "Apple Development" "$APP"

echo "已生成 $APP"

# ./build.sh --install：装到「应用程序」并重启刘海岛
if [[ "${1:-}" == "--install" ]]; then
    pkill -x NotchIsland || true
    rm -rf "/Applications/刘海岛.app"
    cp -R "$APP" /Applications/
    open "/Applications/刘海岛.app"
    echo "已安装到 /Applications 并重新启动"
fi
