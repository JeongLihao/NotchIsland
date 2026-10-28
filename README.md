# 刘海岛（NotchIsland）

给没有刘海的 MacBook 用的「灵动岛」，自用。平时是屏幕顶部中间的一颗小黑胶囊，点开是液态玻璃面板。

## 功能
- 音量 / 亮度提示（接管媒体键，系统自带的提示不再出现）
- 正在播放：任何来源（浏览器、网易云、QQ 音乐……），可控制播放
- 系统状态：CPU、内存、网速，只在展开时采样
- 输入法 / 大写锁定、输出设备切换提示
- 麦克风 / 摄像头使用指示
- 消息提醒：读取系统通知横幅，显示摘要
- 文件暂存区：拖文件到刘海暂存，再拖出去用
- 有应用全屏时自动隐藏

全部由系统事件驱动，不轮询，空闲时几乎不占 CPU。

## 构建
需要 macOS 26（液态玻璃）和钥匙串里的「Apple Development」证书（保证重建后权限不丢）。

```bash
./build.sh            # 只编译，生成 build/刘海岛.app
./build.sh --install  # 编译后装到 /Applications 并重启
```

首次运行需要在「系统设置 → 隐私与安全性 → 辅助功能」里允许刘海岛（媒体键、消息提醒要用）。

## 结构
- `Sources/App.swift`：入口、状态模型、窗口和鼠标处理
- `Sources/NotchViews.swift`：所有界面
- `Sources/*Monitor.swift`：音乐、系统状态、音量亮度、输入法、麦克风摄像头、消息
- `Sources/MediaKeys.swift`：拦截音量亮度键
- `Sources/Shelf.swift`：文件暂存区
- `Helper/NowPlaying.m`：读取「正在播放」的小库，由 `/usr/bin/perl` 加载（macOS 15.4 起只有系统进程能读 MediaRemote）
