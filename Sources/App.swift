import AppKit
import SwiftUI

@main
@MainActor
struct NotchIslandApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: NotchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = NotchController()
    }
}

/// 状态：收起 / 音量亮度提示 / 展开
@MainActor
final class NotchModel: ObservableObject {
    enum HUDKind { case volume, brightness }

    /// 一闪而过的文字提示：输入法、大写锁定、输出设备、麦克风 / 摄像头
    struct Notice: Equatable {
        var symbol: String? = nil
        /// 用一个字代替图标（输入法的「中」「A」）
        var badge: String? = nil
        var text: String
        var tint: Color? = nil
        /// 消息提醒用应用图标
        var icon: NSImage? = nil
        /// 消息提醒对应的消息，点提示时跳过去
        var message: MessageMonitor.Message? = nil
        var delivery: BuddyDelivery? = nil
        var isSummary: Bool { icon != nil || delivery != nil }
    }

    @Published private(set) var isExpanded = false
    @Published private(set) var isHovering = false
    /// 刘海是否「在场」：从全屏回来或刚启动时，先缩在屏幕顶边里，再弹出来
    @Published private(set) var isPresented = false
    @Published private(set) var hud: HUDKind?
    @Published private(set) var hudLevel: Float = 0
    @Published private(set) var hudMuted = false
    @Published private(set) var notice: Notice?
    /// 正有文件拖到刘海上方
    @Published private(set) var dropTargeted = false
    @Published var barHeight: CGFloat = 24

    let music = MusicMonitor()
    let system = SystemMonitor()
    private let levels = LevelMonitor()
    private let mediaKeys = MediaKeys()
    private let input = InputMonitor()
    let privacy = PrivacyMonitor()
    let shelf = ShelfStore()
    let messages = MessageMonitor()
    let buddy = BuddyStore()
    let notes = NotesStore()
    private let arrivals = ArrivalWatcher()
    /// 截图和下载自动放进暂存区
    @Published var autoShelf = UserDefaults.standard.object(forKey: "autoShelf") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoShelf, forKey: "autoShelf") }
    }
    /// 收起时贴边：压成贴着屏幕顶边的一条细线，底下的菜单栏图标大部分露出来、点得到
    /// （没有刘海的 Mac 上系统不会让图标绕开假刘海，11-13 试过占位块、按 ⌘ 让开都不好用）
    @Published private(set) var slim = UserDefaults.standard.bool(forKey: "slimCollapsed")

    func setSlim(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: "slimCollapsed")
        withAnimation(Self.openSpring) { slim = value }
    }
    static let slimHeight: CGFloat = 5
    private var hudHide: DispatchWorkItem?
    private var noticeQueue = NoticeQueue<Notice>()
    private var noticeDuration: TimeInterval = 1.8

    /// 展开时带一点回弹，收起时干脆利落
    static let openSpring = Animation.spring(response: 0.48, dampingFraction: 0.72)
    static let closeSpring = Animation.spring(response: 0.36, dampingFraction: 0.9)
    static let hoverSpring = Animation.spring(response: 0.3, dampingFraction: 0.65)

    /// 展开状态变化时通知窗口（展开时要成为活动窗口，玻璃才是完整效果）
    var onExpandedChange: ((Bool) -> Void)?

    init() {
        shelf.onAdd = { [weak self] count, kind in
            guard let self else { return }
            let delivery = BuddyDelivery(kind: kind, count: count)
            self.buddy.receive(delivery)
            if kind == .dragged, self.buddy.playful {
                self.showNotice(Notice(text: "小克接住了，已放进暂存区", delivery: delivery), duration: 4)
            }
        }
        levels.onChange = { [weak self] kind, level, muted in
            self?.showHUD(kind, level: level, muted: muted)
        }
        mediaKeys.onChange = { [weak self] kind, level, muted in
            self?.showHUD(kind, level: level, muted: muted)
        }
        mediaKeys.onActive = { [weak self] in
            self?.levels.pollsBrightness = false
            // 辅助功能刚授权时，消息监听也要重新挂一次
            self?.messages.attach()
        }
        messages.onMessage = { [weak self] message in
            self?.showNotice(Notice(
                text: message.summary,
                icon: message.icon ?? NSImage(systemSymbolName: "bell.fill", accessibilityDescription: nil),
                message: message
            ), duration: 5)
        }
        // 刚截的图、刚下载完的文件进暂存区，弹一下缩略图；点提示展开就能看到暂存区
        arrivals.onArrival = { [weak self] url, kind in
            guard let self, self.autoShelf else { return }
            let added = self.shelf.add([url], origin: kind == .screenshot ? .screenshot : .download)
            guard added > 0 else { return }
            let name = FileManager.default.displayName(atPath: url.path)
            self.showNotice(Notice(
                text: kind == .screenshot ? "截图已放进暂存区" : "下载好了：\(name)",
                icon: ArrivalWatcher.thumbnail(for: url),
                delivery: self.buddy.playful ? self.buddy.delivery : nil
            ), duration: 4)
        }
        levels.onRouteChange = { [weak self] symbol, name in
            self?.showNotice(Notice(symbol: symbol, text: name))
        }
        input.onNotice = { [weak self] notice in
            self?.showNotice(notice)
        }
        privacy.onStart = { [weak self] camera, app in
            let what = camera ? "摄像头" : "麦克风"
            self?.showNotice(Notice(
                symbol: camera ? "video.fill" : "mic.fill",
                text: app.map { "\($0) 正在用\(what)" } ?? "\(what)已打开",
                tint: camera ? .green : .orange
            ))
        }
    }

    /// 平时是一颗比菜单栏矮的小黑胶囊；有东西在放时稍微变宽，放封面和音柱；鼠标放上去微微鼓起
    var collapsedSize: CGSize {
        // 在放（或刚暂停）时右边有封面和音柱，亮麦克风 / 摄像头小点要再让出一点位置
        let playing = music.showsInCollapsed
        let dots = playing && (privacy.micActive || privacy.cameraActive || messages.unread > 0) ? 12.0 : 0
        if slim { return CGSize(width: playing ? 150 : 110, height: Self.slimHeight) }
        let base = CGSize(width: (playing ? 150 : 110) + dots, height: pillHeight)
        return isHovering ? CGSize(width: base.width + 10, height: base.height + 3) : base
    }
    var hudSize: CGSize { CGSize(width: 200, height: pillHeight) }
    /// 暂存区有文件，或正拖着文件过来时，展开后多一行暂存区
    var showsShelf: Bool { dropTargeted || !shelf.items.isEmpty }
    var showsMessages: Bool { !messages.messages.isEmpty }
    var expandedSize: CGSize {
        CGSize(width: 380, height: 112 + (showsShelf ? 60 : 0) + (showsMessages ? 30 : 0))
    }
    /// 消息提醒要放图标和一行字，比别的提示宽一些
    /// 消息提示同时变高（比菜单栏略高一点），像灵动岛来消息时整体「鼓」起来，而不是被拉成一条扁线
    var noticeSize: CGSize {
        notice?.isSummary == true
            ? CGSize(width: 290, height: pillHeight + 12)
            : CGSize(width: 200, height: pillHeight)
    }
    private var pillHeight: CGFloat { max(18, barHeight - 8) }

    var currentSize: CGSize {
        if !isPresented { return CGSize(width: collapsedSize.width * 0.5, height: 0) }
        if isExpanded { return expandedSize }
        if hud != nil { return hudSize }
        if notice != nil { return noticeSize }
        return collapsedSize
    }

    func setExpanded(_ value: Bool) {
        guard value != isExpanded else { return }
        system.setActive(value)
        if value {
            messages.markRead()
            shelf.refreshAvailability()
            buddy.refresh()
            hudHide?.cancel()
            noticeQueue.clear()
            hud = nil
            notice = nil
        }
        if value { isHovering = false } else { shelf.previewURL = nil }
        // 收起时让内容先淡出（0.1 秒），岛稍后再缩
        withAnimation(value ? Self.openSpring : Self.closeSpring.delay(0.07)) { isExpanded = value }
        onExpandedChange?(value)
    }

    /// 出场：从顶边「垂」下来并带一点回弹；退场一般不需要动画（窗口已经在别的空间里），
    /// 全屏时临时冒出来显示音量 / 亮度后要缩回去，那时用 animated
    func setPresented(_ value: Bool, animated: Bool = false) {
        guard value != isPresented else { return }
        if value {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.68)) { isPresented = true }
        } else if animated {
            withAnimation(Self.closeSpring) { isPresented = false }
        } else {
            isPresented = false
        }
    }

    /// 音量 / 亮度提示出现、结束时通知窗口：全屏时要临时把岛放出来
    var onHUDVisibleChange: ((Bool) -> Void)?

    func setHovering(_ value: Bool) {
        guard value != isHovering, !isExpanded else { return }
        withAnimation(Self.hoverSpring) { isHovering = value }
        // 鼠标停在消息上时先不收，移开 1.5 秒后再收
        if notice?.isSummary == true {
            if value { hudHide?.cancel() } else { scheduleHide(after: 1.5) }
        }
    }

    /// 拖着文件经过刘海时自动展开，露出暂存区
    func setDropTargeted(_ value: Bool) {
        guard value != dropTargeted else { return }
        withAnimation(Self.openSpring) { dropTargeted = value }
        if value { setExpanded(true) }
    }

    private func showHUD(_ kind: HUDKind, level: Float, muted: Bool) {
        guard !isExpanded else { return }
        // 音量 / 亮度要立即响应；被打断的摘要在 HUD 结束后重新显示。
        if let notice {
            noticeQueue.append(notice, duration: noticeDuration, first: true)
        }
        hudLevel = level
        hudMuted = muted
        withAnimation(Self.openSpring) {
            hud = kind
            notice = nil
        }
        scheduleHide(after: 1.6)
        onHUDVisibleChange?(true)
    }

    /// 点消息打开对应应用，随后继续显示排队的提示。
    func tap() {
        guard let message = notice?.message else { return setExpanded(true) }
        messages.markRead()
        advanceNotice()
        messages.jump(to: message) { [weak self] in
            self?.setExpanded(true)
        }
    }

    private func showNotice(_ value: Notice, duration: Double = 1.8) {
        // 展开时消息和文件已经可以看到，不在收起后补播旧提示。
        guard !isExpanded else {
            if value.message != nil { messages.markRead() }
            return
        }
        if hud != nil || (notice != nil && notice != value) {
            noticeQueue.append(value, duration: duration)
            return
        }
        presentNotice(value, duration: duration)
    }

    private func presentNotice(_ value: Notice, duration: TimeInterval) {
        noticeDuration = duration
        withAnimation(value.isSummary ? .spring(response: 0.5, dampingFraction: 0.76) : Self.openSpring) {
            hud = nil
            notice = value
        }
        hudHide?.cancel()
        // 鼠标已经停在岛上时，新摘要同样保持可读。
        if !(isHovering && value.isSummary) { scheduleHide(after: duration) }
    }

    private func advanceNotice() {
        hudHide?.cancel()
        let hadHUD = hud != nil
        if !isExpanded, let next = noticeQueue.pop() {
            presentNotice(next.value, duration: next.duration)
        } else {
            withAnimation(Self.closeSpring.delay(0.07)) {
                hud = nil
                notice = nil
            }
        }
        if hadHUD { onHUDVisibleChange?(false) }
    }

    private func scheduleHide(after seconds: Double) {
        hudHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.advanceNotice() }
        }
        hudHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 能成为活动窗口（不会把整个应用切到前台），按 Esc 收起
final class NotchPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// 管理贴在屏幕顶部中间的透明窗口：点击展开，点外面或按 Esc 收起
@MainActor
final class NotchController {
    private let model = NotchModel()
    private let panel: NotchPanel
    private var monitors: [Any] = []
    private var leaveTimer: Timer?
    /// 别的应用全屏中（岛平时藏起来）
    private var inFullscreen = false
    /// 全屏时为了显示音量 / 亮度临时冒出来
    private var peeking = false
    private var peekEnd: DispatchWorkItem?

    private static let canvas = NSSize(width: 680, height: 240)

    init() {
        panel = NotchPanel(
            contentRect: NSRect(origin: .zero, size: Self.canvas),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        // 不加 .fullScreenAuxiliary：全屏应用的空间里不显示，免得挡住内容
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.onCancel = { [weak self] in self?.model.setExpanded(false) }

        let host = FirstMouseHostingView(rootView: NotchRootView(
            model: model, music: model.music, system: model.system, privacy: model.privacy, shelf: model.shelf, messages: model.messages
        ))
        host.sizingOptions = []
        panel.contentView = host

        // 收起时不用处理：通常是点了别处，那个窗口自然会成为活动窗口
        model.onHUDVisibleChange = { [weak self] visible in
            self?.hudVisibilityChanged(visible)
        }
        model.onExpandedChange = { [weak self] expanded in
            if expanded { self?.panel.makeKey() }
            self?.trackMouse()
        }

        reposition()
        present()

        // 下面全部是事件驱动：没有定时轮询，空闲时不占 CPU

        // 点到别的应用（或桌面、菜单栏）就收起
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.shelf.previewURL == nil else { return }
                self.model.setExpanded(false)
            }
        }) { monitors.append(m) }

        // 鼠标动了才检查悬停 / 移开：在别的应用上方走全局监听，在刘海上方走本地监听
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.trackMouse() }
            return event
        }) { monitors.append(m) }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reposition()
                self?.scheduleVisibilityCheck()
            }
        }
        // 进出全屏都会切换空间，只在这时检查
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleVisibilityCheck() }
            }
        }
    }

    /// 立刻查一次，0.7 秒、1.5 秒后再各查一次
    private func scheduleVisibilityCheck() {
        updateVisibility()
        // 切换空间的动画还没走完时窗口列表可能没更新，过一会儿再各查一次（浏览器全屏比较慢）
        for delay in [0.7, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.updateVisibility() }
            }
        }
    }

    /// 有别的应用全屏时把刘海收走
    private func updateVisibility() {
        guard let screen else { return }
        let hide = Self.hasFullscreenWindow(on: screen)
        inFullscreen = hide
        if hide, panel.isVisible, !peeking {
            model.setExpanded(false)
            model.setPresented(false)
            panel.orderOut(nil)
        } else if !hide {
            if peeking {
                // 正在缩回去时退出了全屏：直接回到平时的样子
                endPeek()
                model.setPresented(true)
            }
            if !panel.isVisible { present() }
        }
    }

    /// 全屏时调音量 / 亮度：岛临时从顶边垂下来显示提示，提示结束后缩回去再藏起来。
    /// 平时岛不进全屏空间（免得进全屏的那一下闪一下），只在冒出来的这段时间允许。
    private func hudVisibilityChanged(_ visible: Bool) {
        guard inFullscreen else { return }
        if visible {
            peekEnd?.cancel()
            peekEnd = nil
            guard !peeking else { return }
            peeking = true
            panel.collectionBehavior.insert(.fullScreenAuxiliary)
            panel.ignoresMouseEvents = true
            model.setPresented(false)
            panel.orderFrontRegardless()
            // 下一轮再出场，才有从顶边垂下来的动画
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.model.setPresented(true) }
            }
        } else if peeking {
            model.setPresented(false, animated: true)
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.peeking, self.inFullscreen else { return }
                    self.panel.orderOut(nil)
                    self.endPeek()
                }
            }
            peekEnd = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }

    private func endPeek() {
        peekEnd?.cancel()
        peekEnd = nil
        peeking = false
        panel.collectionBehavior.remove(.fullScreenAuxiliary)
    }

    /// 窗口先以「缩在顶边」的状态出现，等切换空间的动画差不多结束再弹出来
    private func present() {
        model.setPresented(false)
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.model.setPresented(true)
            }
        }
    }

    /// 有别的应用全屏在这块屏幕上吗？
    /// 同一个应用的普通窗口合起来能铺满整块屏幕（连菜单栏那条也盖住）就算全屏：
    /// 普通窗口盖不到菜单栏那一条，只有全屏能。不能只找「和屏幕一样大的单个窗口」——
    /// Edge / Chrome 全屏时拆成标签栏、地址栏、网页内容好几个窗口，没有一个是整屏大（10-31 实测）。
    /// （以前还看「菜单栏窗口在不在」，但全屏空间里系统照样报告菜单栏在，那条一直没用，去掉了。）
    private static func hasFullscreenWindow(on screen: NSScreen) -> Bool {
        // 首选：直接问系统这块屏幕当前的空间是不是全屏空间（类型 4）。
        // 光看窗口位置不可靠：Edge 全屏时鼠标碰到顶边，菜单栏滑下来，标签栏跟着往下挪，
        // 那一刻就不像全屏了，正好赶上复查就把刘海放回来了（11-01 实测）
        if let type = SpaceInfo.currentSpaceType(of: screen) { return type == SpaceInfo.fullscreenType }
        // 系统接口用不了时才退回按窗口位置猜
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let myPID = ProcessInfo.processInfo.processIdentifier
        var list: [(pid: pid_t, bounds: CGRect)] = []
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            list.append((pid, bounds))
        }
        return coversScreen(list, screen: screen.frame.size)
    }

    /// 把每个应用的普通窗口合起来，看有没有哪个应用铺满了整块屏幕；或者是分屏（第一块屏幕在 CG 坐标里原点是 (0, 0)）
    static func coversScreen(_ windows: [(pid: pid_t, bounds: CGRect)], screen: CGSize) -> Bool {
        var union: [pid_t: CGRect] = [:]
        for (pid, bounds) in windows {
            union[pid] = union[pid].map { $0.union(bounds) } ?? bounds
        }
        let tolerance: CGFloat = 1.5
        func fills(_ rect: CGRect) -> Bool {
            rect.minX <= tolerance && rect.minY <= tolerance
                && rect.maxX >= screen.width - tolerance && rect.maxY >= screen.height - tolerance
        }
        if union.values.contains(where: fills) { return true }
        // 分屏（两个应用各占一半）也是全屏空间：贴着屏幕顶边的窗口合起来铺满
        let touchingTop = windows.map(\.bounds).filter { $0.minY <= tolerance }
        guard let first = touchingTop.first else { return false }
        return fills(touchingTop.dropFirst().reduce(first) { $0.union($1) })
    }

    /// 第一块屏幕就是带菜单栏的那块
    private var screen: NSScreen? { NSScreen.screens.first }

    private func reposition() {
        guard let screen else { return }
        let frame = screen.frame
        model.barHeight = max(NSStatusBar.system.thickness, frame.maxY - screen.visibleFrame.maxY)
        let size = Self.canvas
        panel.setFrame(
            NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height, width: size.width, height: size.height),
            display: true
        )
    }

    /// 鼠标是否在刘海范围内；展开时留一圈余量，鼠标稍微出界不算离开
    private func mouseIsInside() -> Bool {
        guard let screen, panel.isVisible, panel.isOnActiveSpace else { return false }
        let size = model.currentSize
        let rect = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height + 2
        )
        // 拖着文件时范围放宽一点，好瞄准；贴边细线不放宽，免得挡住底下图标的点击
        let slimLine = model.slim && !model.isExpanded && model.hud == nil && model.notice == nil
        let margin: CGFloat = model.isExpanded ? -16 : (Self.mouseIsDown ? -12 : (slimLine ? 0 : -4))
        return rect.insetBy(dx: margin, dy: margin).contains(NSEvent.mouseLocation)
    }

    private static var mouseIsDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    /// 鼠标移动时调用：悬停效果、「哪块区域接收点击」，以及移开后收起
    private func trackMouse() {
        let inside = mouseIsInside()
        model.setHovering(inside)
        panel.ignoresMouseEvents = !(inside || model.isExpanded)

        // 按着鼠标（正在把文件拖进 / 拖出暂存区）时不收起，松开后再动鼠标才收；
        // 正在写随手记时也不收（Esc / 点外面照样收）
        guard model.isExpanded, model.shelf.previewURL == nil, !model.notes.isEditing, !inside, !Self.mouseIsDown else {
            leaveTimer?.invalidate()
            leaveTimer = nil
            return
        }
        // 移开后停 0.25 秒再收起，避免手抖误收；到时鼠标回来了就不收
        guard leaveTimer == nil else { return }
        leaveTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.leaveTimer = nil
                if self.model.shelf.previewURL == nil, !self.model.notes.isEditing,
                   !self.mouseIsInside(), !Self.mouseIsDown { self.model.setExpanded(false) }
            }
        }
    }
}
