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
# 用固定的开发者证书签名：辅助功能权限认的是证书，重新编译后不用再授权一次
codesign --force --sign "Apple Development" "$APP"

echo "已生成 $APP"
