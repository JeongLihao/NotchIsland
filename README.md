# 浮屿（NotchIsland）

给没有刘海的 MacBook 用的「灵动岛」。平时是屏幕顶部中间的一颗小黑胶囊，点开是液态玻璃面板。

A Dynamic Island–style notch for MacBooks without a notch: a tiny black pill at the top of the screen that expands into a Liquid Glass panel with now playing, volume/brightness HUD, file shelf and more. UI text is in Chinese.

<!-- 截图：把展开和收起两张截图放进 docs/ 后在这里引用 -->

## 功能
- **音量 / 亮度提示**：接管媒体键，系统自带的提示不再出现
- **正在播放**：任何来源（浏览器、网易云、QQ 音乐……），收起时显示封面和随主色变化的音柱，展开可控制播放
- **系统状态**：CPU、内存、网速，只在展开时采样
- **小提示**：输入法 / 大写锁定、输出设备切换、麦克风 / 摄像头使用指示、系统通知摘要
- **文件暂存区**：拖文件到刘海暂存，再拖出去用；新截图和下载自动暂存（右键可关）；单击选中、空格预览，右键快速查看 / 共享 / 隔空投送
- **小克陪伴**：不放歌时，面板里有一只像素小伙伴，按时间问候、报天气和下一个日程，心情随 CPU / 内存变化；接到文件、截图或遇到特定天气时会演一段小剧场（可在右键菜单关闭）
- **收起时贴边**：右键可把胶囊压成顶边一条细线，不挡菜单栏图标
- 有应用全屏时自动隐藏；系统开启「减少动态效果」时只展示静态姿态

## 系统要求
- macOS 14 及以上可运行；**macOS 26 起才有液态玻璃效果**，更早的系统用普通材质代替
- 编译需要带 macOS 26 SDK 的 Xcode 或命令行工具（Swift 6）

## 构建与安装

```bash
git clone https://github.com/JeongLihao/NotchIsland.git
cd NotchIsland
./build.sh            # 编译，生成 build/浮屿.app
./build.sh --install  # 编译后装到 /Applications 并启动
```

签名：钥匙串里有「Apple Development」证书时用它签名，重新编译后辅助功能权限不会丢；没有证书时自动改用临时签名（ad-hoc），能正常运行，但每次重新编译后要在系统设置里重新允许一次辅助功能。

首次运行需要在「系统设置 → 隐私与安全性 → 辅助功能」里允许浮屿（媒体键和通知摘要要用）。日历、定位权限是可选的，拒绝后只是不显示日程和天气。

## 隐私
- 所有数据都在本机处理，没有统计、没有上报。
- 唯一的网络请求是天气：用大致位置（保留两位小数，约 1 公里）请求 [Open-Meteo](https://open-meteo.com/)，免费且不需要密钥。
- 通知摘要、日程、正在播放只在本机读取和显示，不保存。暂存区退出即清空。

## 实现说明
- `Sources/App.swift`：入口、状态模型、窗口和鼠标处理
- `Sources/NotchViews.swift`：所有界面
- `Sources/*Monitor.swift`：音乐、系统状态、音量亮度、输入法、麦克风摄像头、消息
- `Sources/MediaKeys.swift`：拦截音量亮度键
- `Sources/Shelf.swift`、`ArrivalWatcher.swift`：文件暂存区与新截图 / 下载监听
- `Sources/Buddy*.swift`：小克陪伴与小剧场
- `Helper/NowPlaying.m`：读取「正在播放」的小库。macOS 15.4 起只有 Apple 签名的进程能读私有框架 MediaRemote，所以由系统自带的 `/usr/bin/perl` 加载它。**这依赖私有接口，系统更新后可能失效。**

主要由系统事件驱动，空闲时几乎不占资源；辅助功能未授权时会轮询亮度作为后备。

## 测试

```bash
swift test
```

覆盖提示恢复、队列过期 / 容量、媒体键失败放行、迟到的下载标记、下载完成改名、文件移动失效、小剧场与便签。Quick Look、共享菜单和真实设备上的媒体键需要手动验收。

## 许可证

[MIT](LICENSE)
